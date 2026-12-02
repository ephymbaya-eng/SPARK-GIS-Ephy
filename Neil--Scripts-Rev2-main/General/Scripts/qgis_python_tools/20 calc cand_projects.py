"""QGIS Processing tool corresponding to 20 calc cand_projects.sql."""

import math
import os
import uuid

from qgis.PyQt.QtCore import QVariant
from qgis.core import (
  QgsCoordinateTransform, QgsFeature, QgsField, QgsFields, QgsGeometry,
  QgsLineString, QgsPoint, QgsProcessing, QgsProcessingAlgorithm, QgsProcessingContext,
  QgsProcessingException, QgsProcessingParameterEnum, QgsProcessingParameterFileDestination, QgsProcessingParameterMultipleLayers,
  QgsProcessingParameterNumber, QgsProcessingParameterVectorLayer,
  QgsSpatialIndex, QgsUnitTypes, QgsVectorFileWriter, QgsWkbTypes,
)


def check_cancel(feedback):
  if feedback.isCanceled():
    raise QgsProcessingException("Processing cancelled; no output published.")


def make_fields():
  fields = QgsFields()
  for name, kind in (("id", QVariant.LongLong), ("rcl_id", QVariant.LongLong),
                     ("chainage", QVariant.LongLong), ("q_d", QVariant.Double)):
    fields.append(QgsField(name, kind))
  return fields


def write_layer(path, layer_name, fields, wkb, crs, context, features, append):
  options = QgsVectorFileWriter.SaveVectorOptions()
  options.driverName = "GPKG"
  options.layerName = layer_name
  options.fileEncoding = "UTF-8"
  if append:
    options.actionOnExistingFile = QgsVectorFileWriter.CreateOrOverwriteLayer
  writer = QgsVectorFileWriter.create(path, fields, wkb, crs, context.transformContext(), options)
  try:
    if writer.hasError() != QgsVectorFileWriter.NoError:
      raise QgsProcessingException(writer.errorMessage())
    for feature in features:
      if not writer.addFeature(feature):
        raise QgsProcessingException(writer.lastError())
    if not writer.flushBuffer():
      raise QgsProcessingException(writer.lastError())
  finally:
    del writer


class CandidateProjects(QgsProcessingAlgorithm):
  def name(self):
    return "candidate_projects"

  def displayName(self):
    return "Candidate projects and cross-sections (script 20)"

  def group(self):
    return "SPARK-GIS Python tools"

  def groupId(self):
    return "spark_gis_python"

  def createInstance(self):
    return CandidateProjects()

  def shortHelpString(self):
    return ("Select ZM river reaches with id or reach_id; length_2d is optional. Existing exclusion "
            "buffer polygon layers are optional; when supplied, points and "
            "cross-sections intersecting any polygon are excluded. "
            "The river CRS must be projected in metres. Set whether M is catchment "
            "area in km² or upstream cell count; area is the default. "
            "Creates two linked layers in a new GeoPackage; inputs are unchanged.")

  def initAlgorithm(self, config=None):
    self.addParameter(QgsProcessingParameterVectorLayer("RIVERS", "ZM river reaches", [QgsProcessing.TypeVectorLine]))
    self.addParameter(QgsProcessingParameterMultipleLayers("EXCLUSIONS", "Existing exclusion buffer polygons (optional)", QgsProcessing.TypeVectorPolygon, optional=True))
    self.addParameter(QgsProcessingParameterEnum("M_UNITS", "River M represents", options=["Catchment area (km²)", "Upstream cell count"], defaultValue=0))
    for key, label, default in (
      ("INTERVAL", "Chainage interval (m)", 1000),
      ("MIN_REACH", "Minimum reach length (m; exclusive)", 2000),
      ("HALF_WIDTH", "Cross-section half width (m)", 200),
      ("CELLS_PER_KM2", "Upstream cells per km²", 116.2),
      ("SPECIFIC_FLOW", "Specific flow per km²", 0.07),
    ):
      self.addParameter(QgsProcessingParameterNumber(key, label, type=QgsProcessingParameterNumber.Double, defaultValue=default))
    self.addParameter(QgsProcessingParameterFileDestination("OUTPUT", "New GeoPackage", "GeoPackage (*.gpkg)"))

  def processAlgorithm(self, parameters, context, feedback):
    rivers = self.parameterAsVectorLayer(parameters, "RIVERS", context)
    exclusions = self.parameterAsLayerList(parameters, "EXCLUSIONS", context)
    if rivers is None or not rivers.isValid():
      raise QgsProcessingException("Select a valid river layer.")
    crs = rivers.crs()
    if not crs.isValid() or crs.isGeographic() or crs.mapUnits() != QgsUnitTypes.DistanceMeters:
      raise QgsProcessingException("River CRS must be projected with metre map units.")
    for layer in exclusions:
      if not layer.isValid() or not layer.crs().isValid() or layer.geometryType() != QgsWkbTypes.PolygonGeometry:
        raise QgsProcessingException("Every exclusion layer must have polygon geometry and a defined CRS.")
    if not QgsWkbTypes.hasZ(rivers.wkbType()) or not QgsWkbTypes.hasM(rivers.wkbType()):
      raise QgsProcessingException("River geometry must have Z and M dimensions.")
    river_fields = rivers.fields().names()
    reach_field = "id" if "id" in river_fields else "reach_id" if "reach_id" in river_fields else None
    if reach_field is None:
      raise QgsProcessingException("River layer needs an id or reach_id field.")
    has_declared_length = "length_2d" in river_fields
    if not has_declared_length:
      feedback.pushInfo("River length_2d field is absent; using 2D geometry length in metres.")
    values = {key: self.parameterAsDouble(parameters, key, context) for key in
              ("INTERVAL", "MIN_REACH", "HALF_WIDTH", "CELLS_PER_KM2", "SPECIFIC_FLOW")}
    m_units = self.parameterAsEnum(parameters, "M_UNITS", context)
    if m_units not in (0, 1):
      raise QgsProcessingException("Select catchment area or upstream cell count for river M.")
    if any(not math.isfinite(value) for value in values.values()) or any(values[k] <= 0 for k in ("INTERVAL", "HALF_WIDTH", "CELLS_PER_KM2")) or any(values[k] < 0 for k in ("MIN_REACH", "SPECIFIC_FLOW")):
      raise QgsProcessingException("Parameters must be finite; interval, width and cells/km² must be positive.")
    output = self.parameterAsFileOutput(parameters, "OUTPUT", context)
    if not output.lower().endswith(".gpkg") or os.path.exists(output):
      raise QgsProcessingException("Choose a new .gpkg filename; existing files are never overwritten.")
    if not exclusions:
      feedback.pushInfo("No exclusion buffer polygons selected; no candidates will be excluded by polygons.")
    check_cancel(feedback)

    exclusion_index = QgsSpatialIndex()
    exclusion_geometries = {}
    for layer in exclusions:
      transform = QgsCoordinateTransform(layer.crs(), crs, context.transformContext())
      for index, feature in enumerate(layer.getFeatures()):
        if index % 256 == 0:
          check_cancel(feedback)
        geom = QgsGeometry(feature.geometry())
        if geom.isNull() or geom.isEmpty():
          continue
        try:
          geom.transform(transform)
        except Exception as exc:
          raise QgsProcessingException(f"Exclusion geometry transform failed: {exc}") from exc
        entry = QgsFeature()
        entry.setId(len(exclusion_geometries))
        entry.setGeometry(geom)
        exclusion_index.addFeature(entry)
        exclusion_geometries[entry.id()] = geom

    point_fields = make_fields()
    line_fields = make_fields()
    points, sections = [], []
    eligible = excluded = 0
    seen_ids = set()
    for index, river in enumerate(rivers.getFeatures()):
      check_cancel(feedback)
      geom = river.geometry()
      if geom.isNull() or geom.isEmpty():
        continue
      reach_id = river[reach_field]
      if reach_id is None or reach_id in seen_ids:
        raise QgsProcessingException("River id values must be unique and non-null.")
      seen_ids.add(reach_id)
      if QgsWkbTypes.isMultiType(geom.wkbType()) or QgsWkbTypes.geometryType(geom.wkbType()) != QgsWkbTypes.LineGeometry:
        raise QgsProcessingException(f"River {reach_id} must be a single LineStringZM.")
      length = geom.length()
      declared_length = river["length_2d"] if has_declared_length else length
      if declared_length is None or not math.isfinite(float(declared_length)) or length <= 0:
        raise QgsProcessingException(f"River {reach_id} has invalid length.")
      if float(declared_length) <= values["MIN_REACH"]:
        continue
      eligible += 1
      offset_left = geom.offsetCurve(values["HALF_WIDTH"], 8, QgsGeometry.JoinStyleRound, 2)
      offset_right = geom.offsetCurve(-values["HALF_WIDTH"], 8, QgsGeometry.JoinStyleRound, 2)
      if offset_left.isEmpty() or offset_right.isEmpty():
        raise QgsProcessingException(f"Offset curve failed for river {reach_id}.")
      # PostGIS ST_OffsetCurve on a ZM line returns XY; nearest points use XY too.
      offset_left = QgsGeometry(offset_left)
      offset_right = QgsGeometry(offset_right)
      offset_left.get().dropZValue()
      offset_right.get().dropZValue()
      distance = values["INTERVAL"]
      while distance <= length + 1e-9:
        check_cancel(feedback)
        point_geom = geom.interpolate(min(distance, length))
        point = point_geom.constGet()
        if not all(math.isfinite(v) for v in (point.x(), point.y(), point.z(), point.m())):
          raise QgsProcessingException(f"River {reach_id} has nonfinite interpolated Z/M.")
        nearby = exclusion_index.intersects(point_geom.boundingBox())
        if any(exclusion_geometries[fid].intersects(point_geom) for fid in nearby):
          excluded += 1
          distance += values["INTERVAL"]
          continue
        left_geom = offset_left.nearestPoint(point_geom)
        right_geom = offset_right.nearestPoint(point_geom)
        left = left_geom.constGet()
        right = right_geom.constGet()
        if not all(math.isfinite(v) for v in (left.x(), left.y(), right.x(), right.y())):
          raise QgsProcessingException(f"Cross-section failed for river {reach_id}.")
        section_geom = QgsGeometry(QgsLineString([QgsPoint(left.x(), left.y(), point.z()), QgsPoint(right.x(), right.y(), point.z())]))
        nearby = exclusion_index.intersects(section_geom.boundingBox())
        if any(exclusion_geometries[fid].intersects(section_geom) for fid in nearby):
          excluded += 1
          distance += values["INTERVAL"]
          continue
        candidate_id = len(points) + 1
        catchment_km2 = point.m() if m_units == 0 else point.m() / values["CELLS_PER_KM2"]
        attributes = [candidate_id, int(reach_id), math.floor(distance + 0.5), catchment_km2 * values["SPECIFIC_FLOW"]]
        candidate = QgsFeature(point_fields)
        candidate.setAttributes(attributes)
        candidate.setGeometry(point_geom)
        points.append(candidate)
        section = QgsFeature(line_fields)
        section.setAttributes(attributes)
        section.setGeometry(section_geom)
        sections.append(section)
        distance += values["INTERVAL"]
      feedback.setProgress(min(85, 85 * (index + 1) / max(rivers.featureCount(), 1)))

    staging = os.path.join(os.path.dirname(os.path.abspath(output)), f".candidate_projects_{uuid.uuid4().hex}.gpkg")
    try:
      check_cancel(feedback)
      write_layer(staging, "cand_projects", point_fields, QgsWkbTypes.PointZM, crs, context, points, False)
      check_cancel(feedback)
      write_layer(staging, "cand_project_cross_sections", line_fields, QgsWkbTypes.LineStringZ, crs, context, sections, True)
      check_cancel(feedback)
      if os.path.exists(output):
        raise QgsProcessingException("Output appeared during processing; refusing to overwrite it.")
      os.rename(staging, output)
    finally:
      for suffix in ("", "-wal", "-shm", "-journal"):
        path = staging + suffix
        if os.path.exists(path):
          os.unlink(path)
    feedback.pushInfo(f"Eligible reaches: {eligible}; polygon-excluded candidates: {excluded}; candidates and cross-sections: {len(points)}.")
    feedback.setProgress(100)
    if context.project() is not None:
      for name in ("cand_projects", "cand_project_cross_sections"):
        uri = f"{output}|layername={name}"
        context.addLayerToLoadOnCompletion(uri, QgsProcessingContext.LayerDetails(name, context.project(), "OUTPUT"))
    return {"OUTPUT": output}
