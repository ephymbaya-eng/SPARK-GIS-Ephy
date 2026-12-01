"""QGIS Processing conversion of 22 calc cand_tunnels.sql (not 22.1)."""

import math
import os
import uuid

import shapely
from shapely.geometry import LineString
from shapely.ops import nearest_points
from shapely.strtree import STRtree
from qgis.PyQt.QtCore import QVariant
from qgis.core import (
  QgsCoordinateTransform, QgsFeature, QgsField, QgsFields, QgsGeometry,
  QgsProcessing, QgsProcessingAlgorithm, QgsProcessingContext,
  QgsProcessingException, QgsProcessingParameterFileDestination,
  QgsProcessingParameterNumber, QgsProcessingParameterVectorLayer,
  QgsUnitTypes, QgsVectorFileWriter, QgsWkbTypes,
)


def check_cancel(feedback):
  if feedback.isCanceled():
    raise QgsProcessingException("Processing cancelled; no output published.")


def transformed(geometry, source_crs, target_crs, context):
  result = QgsGeometry(geometry)
  result.transform(QgsCoordinateTransform(source_crs, target_crs, context.transformContext()))
  return result


def xy(geometry):
  return shapely.force_2d(shapely.from_wkb(bytes(geometry.asWkb())))


class CandidateTunnels(QgsProcessingAlgorithm):
  def name(self):
    return "candidate_tunnels"

  def displayName(self):
    return "Candidate tunnels (script 22)"

  def group(self):
    return "SPARK-GIS Python tools"

  def groupId(self):
    return "spark_gis_python"

  def createInstance(self):
    return CandidateTunnels()

  def shortHelpString(self):
    return ("Select candidate points and cross-sections from script 20, river reaches, "
            "and the tunnel_table diameter/material lookup. This is the maintained "
            "script 22 calculation, not the 22.1 surge-routing variant.")

  def initAlgorithm(self, config=None):
    self.addParameter(QgsProcessingParameterVectorLayer("PROJECTS", "Candidate project points (script 20)", [QgsProcessing.TypeVectorPoint]))
    self.addParameter(QgsProcessingParameterVectorLayer("SECTIONS", "Candidate cross-sections (script 20)", [QgsProcessing.TypeVectorLine]))
    self.addParameter(QgsProcessingParameterVectorLayer("RIVERS", "River reaches", [QgsProcessing.TypeVectorLine]))
    self.addParameter(QgsProcessingParameterVectorLayer("DESIGN", "Tunnel diameter/material lookup (tunnel_table)"))
    for key, label, default in (
      ("MAX_DISTANCE", "Maximum project distance (m)", 10000),
      ("RIVER_DISTANCE", "Maximum source-point distance to river (m)", 1),
      ("VELOCITY", "Maximum tunnel velocity (m/s)", 3),
      ("DIAMETER_STEP", "Diameter increment (m)", 0.5),
      ("MIN_HEAD", "Minimum gross head (m; exclusive)", 10),
      ("MIN_GRADIENT", "Minimum tunnel gradient (m/m; exclusive)", 0.01),
      ("MIN_DIAMETER", "Minimum internal diameter (m; inclusive)", 2.5),
      ("EXCAVATION_RATE", "Excavation rate (USD/m³)", 117),
      ("SHOTCRETE_RATE", "Shotcrete rate (USD/m³)", 284),
      ("LINING_RATE", "Lining rate (USD/m³)", 406),
      ("REBAR_RATE", "Rebar rate (USD/t)", 1738),
      ("COST_UPLIFT", "Cost uplift", 1.5),
    ):
      self.addParameter(QgsProcessingParameterNumber(key, label, type=QgsProcessingParameterNumber.Double, defaultValue=default))
    self.addParameter(QgsProcessingParameterFileDestination("OUTPUT", "New GeoPackage", "GeoPackage (*.gpkg)"))

  def processAlgorithm(self, parameters, context, feedback):
    projects = self.parameterAsVectorLayer(parameters, "PROJECTS", context)
    sections = self.parameterAsVectorLayer(parameters, "SECTIONS", context)
    rivers = self.parameterAsVectorLayer(parameters, "RIVERS", context)
    design = self.parameterAsVectorLayer(parameters, "DESIGN", context)
    if any(layer is None or not layer.isValid() for layer in (projects, sections, rivers, design)):
      raise QgsProcessingException("Select valid project, cross-section, river and design layers.")
    crs = projects.crs()
    if not crs.isValid() or crs.isGeographic() or crs.mapUnits() != QgsUnitTypes.DistanceMeters:
      raise QgsProcessingException("Project CRS must be projected in metres.")
    if not sections.crs().isValid() or not rivers.crs().isValid():
      raise QgsProcessingException("Sections and rivers need defined CRSs.")
    if projects.geometryType() != QgsWkbTypes.PointGeometry or sections.geometryType() != QgsWkbTypes.LineGeometry or rivers.geometryType() != QgsWkbTypes.LineGeometry:
      raise QgsProcessingException("Projects must be points; sections and rivers must be lines.")
    for layer, required in ((projects, ("id", "q_d")), (sections, ("id",)),
                            (design, ("intd_m", "xa_m2", "sh_a_m2", "lin_a_m2", "reb_t_m2"))):
      if any(name not in layer.fields().names() for name in required):
        raise QgsProcessingException(f"{layer.name()} lacks required fields: {', '.join(required)}.")
    names = ("MAX_DISTANCE", "RIVER_DISTANCE", "VELOCITY", "DIAMETER_STEP", "MIN_HEAD",
             "MIN_GRADIENT", "MIN_DIAMETER", "EXCAVATION_RATE", "SHOTCRETE_RATE",
             "LINING_RATE", "REBAR_RATE", "COST_UPLIFT")
    settings = {name: self.parameterAsDouble(parameters, name, context) for name in names}
    if any(not math.isfinite(value) for value in settings.values()) or any(settings[name] <= 0 for name in ("MAX_DISTANCE", "VELOCITY", "DIAMETER_STEP", "COST_UPLIFT")) or any(settings[name] < 0 for name in ("RIVER_DISTANCE", "MIN_HEAD", "MIN_GRADIENT", "MIN_DIAMETER", "EXCAVATION_RATE", "SHOTCRETE_RATE", "LINING_RATE", "REBAR_RATE")):
      raise QgsProcessingException("Parameters must be finite; distance, velocity, diameter step and uplift must be positive.")
    output = self.parameterAsFileOutput(parameters, "OUTPUT", context)
    if not output.lower().endswith(".gpkg") or os.path.exists(output):
      raise QgsProcessingException("Choose a new .gpkg filename; existing files are never overwritten.")
    check_cancel(feedback)

    designs = {}
    for feature in design.getFeatures():
      values = [feature[name] for name in ("intd_m", "xa_m2", "sh_a_m2", "lin_a_m2", "reb_t_m2")]
      if any(value is None or not math.isfinite(float(value)) or float(value) < 0 for value in values):
        raise QgsProcessingException("Tunnel design table contains missing, nonfinite or negative values.")
      designs.setdefault(round(float(values[0]), 9), []).append(tuple(float(value) for value in values[1:]))
    cross_sections = {}
    for feature in sections.getFeatures():
      check_cancel(feedback)
      section_id = feature["id"]
      if section_id in cross_sections:
        raise QgsProcessingException("Cross-section IDs must be unique.")
      geometry = transformed(feature.geometry(), sections.crs(), crs, context)
      if geometry.isNull() or geometry.isEmpty():
        continue
      vertices = list(geometry.vertices())
      if len(vertices) < 2 or any(not math.isfinite(vertex.z()) for vertex in vertices) or max(vertex.z() for vertex in vertices) - min(vertex.z() for vertex in vertices) > 1e-6:
        raise QgsProcessingException(f"Section {section_id} needs a constant finite Z.")
      cross_sections[section_id] = (xy(geometry), vertices[0].z())

    point_rows, point_shapes = [], []
    seen_ids = set()
    for feature in projects.getFeatures():
      check_cancel(feedback)
      project_id = feature["id"]
      if project_id is None or project_id in seen_ids:
        raise QgsProcessingException("Project IDs must be unique and non-null.")
      seen_ids.add(project_id)
      if project_id not in cross_sections:
        raise QgsProcessingException(f"Project {project_id} has no cross-section.")
      geometry = feature.geometry()
      if geometry.isNull() or geometry.isEmpty() or not QgsWkbTypes.hasZ(geometry.wkbType()):
        raise QgsProcessingException(f"Project {project_id} needs a Z point.")
      q_d = float(feature["q_d"])
      if not math.isfinite(q_d):
        raise QgsProcessingException(f"Project {project_id} has nonfinite flow.")
      point = geometry.constGet()
      point_rows.append((int(project_id), xy(geometry), point.z(), q_d, *cross_sections[project_id]))
      point_shapes.append(xy(geometry))
    point_tree = STRtree(point_shapes) if point_shapes else None

    river_shapes = []
    for feature in rivers.getFeatures():
      check_cancel(feedback)
      geometry = transformed(feature.geometry(), rivers.crs(), crs, context)
      if not geometry.isNull() and not geometry.isEmpty():
        river_shapes.append(xy(geometry))
    river_tree = STRtree(river_shapes) if river_shapes else None
    schema = QgsFields()
    for name, kind in (("id", QVariant.LongLong), ("cp1_id", QVariant.LongLong),
                       ("cp2_id", QVariant.LongLong), ("int_d", QVariant.Double),
                       ("tunnel_gh", QVariant.Int), ("tunnel_usd", QVariant.LongLong)):
      schema.append(QgsField(name, kind))
    rows = []
    if point_tree is not None and river_tree is not None:
      for index, (cp1_id, cp1, z1, q_d, xs1, xs1_z) in enumerate(point_rows):
        check_cancel(feedback)
        touching_rivers = [river_shapes[int(key)] for key in river_tree.query(cp1.buffer(settings["RIVER_DISTANCE"])) if cp1.distance(river_shapes[int(key)]) <= settings["RIVER_DISTANCE"]]
        if not touching_rivers or q_d < 0:
          continue
        diameter = math.ceil(math.sqrt(q_d / settings["VELOCITY"] / math.pi * 4) / settings["DIAMETER_STEP"]) * settings["DIAMETER_STEP"]
        if diameter < settings["MIN_DIAMETER"] or round(diameter, 9) not in designs:
          continue
        for key in point_tree.query(cp1.buffer(settings["MAX_DISTANCE"])):
          cp2_id, cp2, z2, _, xs2, xs2_z = point_rows[int(key)]
          if cp1_id == cp2_id or cp1.distance(cp2) > settings["MAX_DISTANCE"]:
            continue
          plan_distance = cp1.distance(cp2)
          if plan_distance == 0:
            continue
          head = round(z1 - z2)
          if head <= settings["MIN_HEAD"] or (z1 - z2) / plan_distance <= settings["MIN_GRADIENT"]:
            continue
          a, b = nearest_points(xs1, xs2)
          tunnel_length = round(math.hypot(a.distance(b), xs1_z - xs2_z))
          if tunnel_length == 0:
            continue
          plan_line = LineString([a, b])
          if any(river_shapes[int(river_key)].crosses(plan_line) for river_key in river_tree.query(plan_line)):
            continue
          tunnel = LineString([(a.x, a.y, xs1_z), (b.x, b.y, xs2_z)])
          for _ in touching_rivers:
            for xa, sh, lin, reb in designs[round(diameter, 9)]:
              usd = round(tunnel_length * (xa * settings["EXCAVATION_RATE"] + sh * settings["SHOTCRETE_RATE"] + lin * settings["LINING_RATE"] + reb * settings["REBAR_RATE"]) * settings["COST_UPLIFT"])
              rows.append(([len(rows) + 1, cp1_id, cp2_id, diameter, head, usd], tunnel))
        feedback.setProgress(min(90, 90 * (index + 1) / max(len(point_rows), 1)))

    staging = os.path.join(os.path.dirname(os.path.abspath(output)), f".candidate_tunnels_{uuid.uuid4().hex}.gpkg")
    try:
      options = QgsVectorFileWriter.SaveVectorOptions()
      options.driverName = "GPKG"
      options.layerName = "cand_tunnels"
      writer = QgsVectorFileWriter.create(staging, schema, QgsWkbTypes.LineStringZ, crs, context.transformContext(), options)
      try:
        if writer.hasError() != QgsVectorFileWriter.NoError:
          raise QgsProcessingException(writer.errorMessage())
        for attributes, shape in rows:
          check_cancel(feedback)
          feature = QgsFeature(schema)
          feature.setAttributes(attributes)
          geometry = QgsGeometry()
          geometry.fromWkb(shapely.to_wkb(shape))
          feature.setGeometry(geometry)
          if not writer.addFeature(feature):
            raise QgsProcessingException(writer.lastError())
        if not writer.flushBuffer():
          raise QgsProcessingException(writer.lastError())
      finally:
        del writer
      check_cancel(feedback)
      if os.path.exists(output):
        raise QgsProcessingException("Output appeared during processing; refusing to overwrite it.")
      os.rename(staging, output)
    finally:
      for suffix in ("", "-wal", "-shm", "-journal"):
        path = staging + suffix
        if os.path.exists(path):
          os.unlink(path)
    feedback.pushInfo(f"Candidate tunnels: {len(rows)}.")
    feedback.setProgress(100)
    if context.project() is not None:
      context.addLayerToLoadOnCompletion(output + "|layername=cand_tunnels", QgsProcessingContext.LayerDetails("cand_tunnels", context.project(), "OUTPUT"))
    return {"OUTPUT": output}
