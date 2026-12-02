"""QGIS Processing conversion of 23 calc cand_summary.sql."""

import math
import os
import uuid
from collections import defaultdict
from decimal import Decimal, ROUND_HALF_UP

from qgis.PyQt.QtCore import QVariant
from qgis.core import (
  QgsFeature, QgsField, QgsFields, QgsProcessing, QgsProcessingAlgorithm,
  QgsProcessingContext, QgsProcessingException, QgsProcessingParameterFileDestination,
  QgsProcessingParameterNumber, QgsProcessingParameterVectorLayer,
  QgsUnitTypes, QgsVectorFileWriter, QgsWkbTypes,
)


def check_cancel(feedback):
  if feedback.isCanceled():
    raise QgsProcessingException("Processing cancelled; no output published.")


def whole(value):
  return int(Decimal(str(value)).quantize(Decimal("1"), rounding=ROUND_HALF_UP))


class CandidateSummary(QgsProcessingAlgorithm):
  def name(self):
    return "candidate_summary"

  def displayName(self):
    return "Candidate summary (script 23)"

  def group(self):
    return "SPARK-GIS Python tools"

  def groupId(self):
    return "spark_gis_python"

  def createInstance(self):
    return CandidateSummary()

  def shortHelpString(self):
    return ("Select candidate project points from script 20, reservoir polygons from "
            "script 21 and tunnels from script 22. Writes the lowest cost passing "
            "options per project as a nonspatial GeoPackage table; ties are retained.")

  def initAlgorithm(self, config=None):
    self.addParameter(QgsProcessingParameterVectorLayer("PROJECTS", "Candidate project points (script 20)", [QgsProcessing.TypeVectorPoint]))
    self.addParameter(QgsProcessingParameterVectorLayer("RESERVOIRS", "Candidate reservoir polygons (script 21)", [QgsProcessing.TypeVectorPolygon]))
    self.addParameter(QgsProcessingParameterVectorLayer("TUNNELS", "Candidate tunnels (script 22)", [QgsProcessing.TypeVectorLine]))
    for key, label, default in (
      ("OTHER_COSTS", "Other costs (USD)", 10000000),
      ("MIN_DAM_HEAD", "Minimum dam head (m; inclusive)", 20),
      ("MIN_MW", "Minimum capacity (MW; exclusive)", 30),
      ("MIN_DENSITY", "Minimum power density (W/m²; inclusive)", 10),
      ("POWER_FACTOR", "Power factor (MW per m³/s per m)", 0.0085),
      ("FREEBOARD", "Dam freeboard (m)", 5),
      ("FOUNDATION", "Dam foundation depth (m)", 10),
      ("DAM_MULTIPLIER", "Dam cost multiplier", 0.7),
      ("DAM_A", "Dam cost coefficient a (million USD)", 0.0039),
      ("DAM_B", "Dam height exponent b", 1.5681),
      ("DAM_C", "Crest length exponent c", 0.6148),
      ("PH_SUB_A", "Powerhouse substructure coefficient a", 28.002),
      ("PH_SUB_B", "Powerhouse substructure coefficient b", 8341),
      ("PH_SUPER_A", "Powerhouse superstructure coefficient a", 75.221),
      ("PH_SUPER_B", "Powerhouse superstructure coefficient b", -8996.3),
      ("PH_CONCRETE_RATE", "Powerhouse concrete rate (USD/m³)", 397),
      ("PH_STEEL_RATE", "Powerhouse steel rate (t/m³)", 0.1),
      ("PH_STEEL_USD", "Powerhouse steel rate (USD/t)", 4000),
      ("EM_A", "Electromechanical cost coefficient a (million USD)", 1.768304),
      ("EM_B", "Electromechanical capacity exponent b", 0.7634),
    ):
      self.addParameter(QgsProcessingParameterNumber(key, label, type=QgsProcessingParameterNumber.Double, defaultValue=default))
    self.addParameter(QgsProcessingParameterFileDestination("OUTPUT", "New GeoPackage", "GeoPackage (*.gpkg)"))

  def processAlgorithm(self, parameters, context, feedback):
    projects = self.parameterAsVectorLayer(parameters, "PROJECTS", context)
    reservoirs = self.parameterAsVectorLayer(parameters, "RESERVOIRS", context)
    tunnels = self.parameterAsVectorLayer(parameters, "TUNNELS", context)
    if any(layer is None or not layer.isValid() for layer in (projects, reservoirs, tunnels)):
      raise QgsProcessingException("Select valid project, reservoir and tunnel layers.")
    if not projects.crs().isValid() or projects.crs().isGeographic() or projects.crs().mapUnits() != QgsUnitTypes.DistanceMeters:
      raise QgsProcessingException("Project CRS must be projected in metres.")
    for layer, required in (
      (projects, ("id", "q_d")),
      (reservoirs, ("id", "cp_id", "rcl_id", "res_z", "res_area", "res_crest_len", "res_vol")),
      (tunnels, ("id", "cp1_id", "tunnel_gh", "tunnel_usd")),
    ):
      if any(name not in layer.fields().names() for name in required):
        raise QgsProcessingException(f"{layer.name()} lacks required fields: {', '.join(required)}.")
    names = ("OTHER_COSTS", "MIN_DAM_HEAD", "MIN_MW", "MIN_DENSITY", "POWER_FACTOR",
             "FREEBOARD", "FOUNDATION", "DAM_MULTIPLIER", "DAM_A", "DAM_B", "DAM_C",
             "PH_SUB_A", "PH_SUB_B", "PH_SUPER_A", "PH_SUPER_B", "PH_CONCRETE_RATE",
             "PH_STEEL_RATE", "PH_STEEL_USD", "EM_A", "EM_B")
    settings = {name: self.parameterAsDouble(parameters, name, context) for name in names}
    if any(not math.isfinite(value) for value in settings.values()) or settings["POWER_FACTOR"] <= 0 or settings["OTHER_COSTS"] < 0 or settings["MIN_MW"] < 0 or settings["MIN_DENSITY"] < 0:
      raise QgsProcessingException("Summary parameters must be finite, with positive power factor and nonnegative cost and thresholds.")
    output = self.parameterAsFileOutput(parameters, "OUTPUT", context)
    if not output.lower().endswith(".gpkg") or os.path.exists(output):
      raise QgsProcessingException("Choose a new .gpkg filename; existing files are never overwritten.")
    check_cancel(feedback)

    project_data = {}
    for feature in projects.getFeatures():
      check_cancel(feedback)
      if feature["id"] in project_data:
        raise QgsProcessingException("Project IDs must be unique.")
      geometry = feature.geometry()
      if geometry.isNull() or geometry.isEmpty() or not QgsWkbTypes.hasZ(geometry.wkbType()):
        raise QgsProcessingException(f"Project {feature['id']} needs a Z point.")
      q_d = float(feature["q_d"])
      z = geometry.constGet().z()
      if not math.isfinite(q_d) or not math.isfinite(z):
        raise QgsProcessingException("Project flow and Z must be finite.")
      project_data[int(feature["id"])] = (q_d, z)

    reservoir_groups = defaultdict(list)
    for feature in reservoirs.getFeatures():
      check_cancel(feedback)
      values = [feature[name] for name in ("res_z", "res_area", "res_crest_len")]
      if any(value is None or not math.isfinite(float(value)) for value in values):
        raise QgsProcessingException("Reservoir elevation, area and crest length must be finite.")
      volume = feature["res_vol"]
      if volume is not None and not math.isfinite(float(volume)):
        raise QgsProcessingException("Reservoir interval volume must be finite or null.")
      reservoir_groups[int(feature["cp_id"])].append((int(feature["id"]), int(feature["rcl_id"]),
                                                       float(values[0]), float(values[1]),
                                                       float(values[2]), None if volume is None else float(volume)))

    tunnel_groups = defaultdict(list)
    for feature in tunnels.getFeatures():
      check_cancel(feedback)
      if feature["tunnel_gh"] is None or feature["tunnel_usd"] is None:
        continue
      head, cost = float(feature["tunnel_gh"]), float(feature["tunnel_usd"])
      if not math.isfinite(head) or not math.isfinite(cost):
        raise QgsProcessingException("Tunnel head and cost must be finite.")
      if head >= 0 and cost >= 0:
        tunnel_groups[int(feature["cp1_id"])].append((int(feature["id"]), head, whole(cost)))

    summary_fields = QgsFields()
    for name, kind in (
      ("id", QVariant.LongLong), ("cp_id", QVariant.LongLong), ("cr_id", QVariant.LongLong),
      ("tunnel_id", QVariant.LongLong), ("rcl_id", QVariant.LongLong), ("q_d", QVariant.Double),
      ("tunn_gh", QVariant.Double), ("dam_gh", QVariant.Double), ("total_gh", QVariant.Double),
      ("fsl", QVariant.Double), ("res_crest_len", QVariant.Double), ("res_area", QVariant.Double),
      ("active_res_vol", QVariant.Double), ("cumul_res_vol", QVariant.Double),
      ("daily_storage_frac", QVariant.Double), ("tot_mw", QVariant.Double), ("pd", QVariant.Double),
      ("dam_cost_usd", QVariant.LongLong), ("tunnel_cost_usd", QVariant.LongLong),
      ("ps_cost_usd", QVariant.LongLong), ("em_cost_usd", QVariant.LongLong),
      ("other_costs_usd", QVariant.LongLong), ("tot_cost", QVariant.LongLong),
      ("cost_per_mw", QVariant.LongLong),
    ):
      summary_fields.append(QgsField(name, kind))

    rows = []
    ambiguous_projects = 0
    for index, (cp_id, group) in enumerate(reservoir_groups.items()):
      check_cancel(feedback)
      if cp_id not in project_data:
        continue
      q_d, point_z = project_data[cp_id]
      levels = defaultdict(list)
      for reservoir in group:
        levels[reservoir[2]].append(reservoir)
      cumulative = 0.0
      ambiguous = False
      storage = {}
      for elevation in sorted(levels):
        level = levels[elevation]
        if len(level) > 1 or any(item[5] is None for item in level):
          ambiguous = True
        if not ambiguous:
          cumulative += sum(item[5] for item in level)
        for item in level:
          storage[item[0]] = None if ambiguous else cumulative
      if ambiguous:
        ambiguous_projects += 1

      options = []
      for cr_id, rcl_id, fsl, area, crest_length, active_volume in group:
        dam_head = fsl - point_z
        if q_d <= 0 or area <= 0 or crest_length <= 0 or active_volume is None or active_volume < 0 or dam_head < settings["MIN_DAM_HEAD"]:
          continue
        for tunnel_id, tunnel_head, tunnel_cost in [(None, 0.0, 0), *tunnel_groups[cp_id]]:
          total_head = dam_head + tunnel_head
          capacity = total_head * q_d * settings["POWER_FACTOR"]
          if capacity <= settings["MIN_MW"]:
            continue
          density = capacity * 1e6 / area
          if density < settings["MIN_DENSITY"]:
            continue
          dam_cost = whole(settings["DAM_A"] * (dam_head + settings["FREEBOARD"] + settings["FOUNDATION"]) ** settings["DAM_B"] * crest_length ** settings["DAM_C"] * settings["DAM_MULTIPLIER"] * 1e6)
          sub_volume = settings["PH_SUB_A"] * q_d + settings["PH_SUB_B"]
          super_volume = max(settings["PH_SUPER_A"] * q_d + settings["PH_SUPER_B"], 0)
          ps_cost = whole((sub_volume + super_volume) * (settings["PH_CONCRETE_RATE"] + settings["PH_STEEL_RATE"] * settings["PH_STEEL_USD"]))
          em_cost = whole(settings["EM_A"] * capacity ** settings["EM_B"] * 1e6)
          other_cost = whole(settings["OTHER_COSTS"])
          total_cost = dam_cost + tunnel_cost + ps_cost + em_cost + other_cost
          ratio = Decimal(total_cost) / Decimal(str(capacity))
          values = [None, cp_id, cr_id, tunnel_id, rcl_id, q_d, tunnel_head, dam_head,
                    total_head, fsl, crest_length, area, active_volume, storage[cr_id],
                    active_volume / q_d / 86400, capacity, density, dam_cost, tunnel_cost,
                    ps_cost, em_cost, other_cost, total_cost, whole(ratio)]
          options.append((ratio, values))
      if options:
        cheapest = min(ratio for ratio, _ in options)
        for ratio, values in options:
          if ratio == cheapest:
            values[0] = len(rows) + 1
            rows.append(values)
      feedback.setProgress(min(90, 90 * (index + 1) / max(len(reservoir_groups), 1)))

    staging = os.path.join(os.path.dirname(os.path.abspath(output)), f".candidate_summary_{uuid.uuid4().hex}.gpkg")
    try:
      options = QgsVectorFileWriter.SaveVectorOptions()
      options.driverName = "GPKG"
      options.layerName = "cand_summary"
      writer = QgsVectorFileWriter.create(staging, summary_fields, QgsWkbTypes.NoGeometry, projects.crs(), context.transformContext(), options)
      try:
        if writer.hasError() != QgsVectorFileWriter.NoError:
          raise QgsProcessingException(writer.errorMessage())
        for values in rows:
          check_cancel(feedback)
          feature = QgsFeature(summary_fields)
          feature.setAttributes(values)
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
    feedback.pushInfo(f"Best-cost options: {len(rows)}; projects with ambiguous cumulative storage: {ambiguous_projects}.")
    feedback.setProgress(100)
    if context.project() is not None:
      context.addLayerToLoadOnCompletion(output + "|layername=cand_summary", QgsProcessingContext.LayerDetails("cand_summary", context.project(), "OUTPUT"))
    return {"OUTPUT": output}
