"""QGIS Processing conversion of 21 calc cand_reservoirs.sql."""

import math
import os
import uuid
from collections import defaultdict

import shapely
from shapely.geometry import LineString, MultiLineString, MultiPolygon, Polygon
from shapely.ops import split, substring
from qgis.PyQt.QtCore import QVariant
from qgis.core import (
  QgsCoordinateTransform, QgsFeature, QgsField, QgsFields, QgsGeometry,
  QgsProcessing, QgsProcessingAlgorithm, QgsProcessingContext,
  QgsProcessingException, QgsProcessingParameterFileDestination,
  QgsProcessingParameterMultipleLayers, QgsProcessingParameterNumber,
  QgsProcessingParameterVectorLayer, QgsSpatialIndex, QgsUnitTypes,
  QgsVectorFileWriter, QgsWkbTypes,
)


def xy(geometry):
  return shapely.force_2d(shapely.from_wkb(bytes(geometry.asWkb())))


def qgeom(geometry):
  result = QgsGeometry()
  result.fromWkb(shapely.to_wkb(geometry))
  return result


def parts(geometry, kind):
  if geometry.is_empty:
    return []
  if geometry.geom_type == kind:
    return [geometry]
  return [item for part in geometry.geoms for item in parts(part, kind)] if hasattr(geometry, "geoms") else []


def side_offset_line(section, distance):
  """Offset a section, retaining a usable side probe if GEOS drops the full curve."""
  offset = xy(qgeom(section).offsetCurve(distance, 8, QgsGeometry.JoinStyleRound, 2))
  if not offset.is_empty and offset.length > 0:
    return offset
  try:
    offset = shapely.offset_curve(section, distance, quad_segs=8)
    if not offset.is_empty and offset.length > 0:
      return offset
  except shapely.GEOSException:
    pass
  shifted = []
  for start, end in zip(section.coords, list(section.coords)[1:]):
    dx, dy = end[0] - start[0], end[1] - start[1]
    length = math.hypot(dx, dy)
    if length == 0:
      continue
    move_x, move_y = -distance * dy / length, distance * dx / length
    shifted.append(LineString([(start[0] + move_x, start[1] + move_y),
                               (end[0] + move_x, end[1] + move_y)]))
  return MultiLineString(shifted) if shifted else LineString()


def crest_between_crossings(section, points):
  """Trace the section between two contour crossings despite polygon precision gaps."""
  positions = sorted(section.project(point) for point in points)
  if len(positions) != 2 or positions[1] <= positions[0]:
    return LineString()
  return substring(section, positions[0], positions[1])


def check_cancel(feedback):
  if feedback.isCanceled():
    raise QgsProcessingException("Processing cancelled; no output published.")


def fields():
  result = QgsFields()
  for name, kind in (("id", QVariant.LongLong), ("rcl_id", QVariant.LongLong),
                     ("cp_id", QVariant.LongLong), ("res_z", QVariant.Double),
                     ("res_area", QVariant.LongLong), ("res_crest_len", QVariant.Double),
                     ("res_vol", QVariant.LongLong)):
    result.append(QgsField(name, kind))
  return result


def write_layer(path, name, schema, wkb, crs, context, rows, append):
  options = QgsVectorFileWriter.SaveVectorOptions()
  options.driverName = "GPKG"
  options.layerName = name
  options.fileEncoding = "UTF-8"
  if append:
    options.actionOnExistingFile = QgsVectorFileWriter.CreateOrOverwriteLayer
  writer = QgsVectorFileWriter.create(path, schema, wkb, crs, context.transformContext(), options)
  try:
    if writer.hasError() != QgsVectorFileWriter.NoError:
      raise QgsProcessingException(writer.errorMessage())
    for attributes, geometry in rows:
      feature = QgsFeature(schema)
      feature.setAttributes(attributes)
      feature.setGeometry(qgeom(geometry))
      if not writer.addFeature(feature):
        raise QgsProcessingException(writer.lastError())
    if not writer.flushBuffer():
      raise QgsProcessingException(writer.lastError())
  finally:
    del writer


class CandidateReservoirs(QgsProcessingAlgorithm):
  def name(self):
    return "candidate_reservoirs"

  def displayName(self):
    return "Candidate reservoirs (script 21)"

  def group(self):
    return "SPARK-GIS Python tools"

  def groupId(self):
    return "spark_gis_python"

  def createInstance(self):
    return CandidateReservoirs()

  def shortHelpString(self):
    return ("Select cross-sections from script 20, Z contours, river reaches and "
            "optional existing exclusion buffer polygons. Writes linked reservoir polygons "
            "and crest lines to a new GeoPackage.")

  def initAlgorithm(self, config=None):
    self.addParameter(QgsProcessingParameterVectorLayer("SECTIONS", "Project cross-sections (script 20)", [QgsProcessing.TypeVectorLine]))
    self.addParameter(QgsProcessingParameterVectorLayer("CONTOURS", "Elevation contours with Z", [QgsProcessing.TypeVectorLine]))
    self.addParameter(QgsProcessingParameterVectorLayer("RIVERS", "River reaches", [QgsProcessing.TypeVectorLine]))
    self.addParameter(QgsProcessingParameterMultipleLayers("EXCLUSIONS", "Existing exclusion buffer polygons (optional)", QgsProcessing.TypeVectorPolygon, optional=True))
    self.addParameter(QgsProcessingParameterNumber("CONTOUR_INTERVAL", "Contour interval (m)", type=QgsProcessingParameterNumber.Double, defaultValue=10))
    self.addParameter(QgsProcessingParameterNumber("SIDE_OFFSET", "Reservoir side offset (m)", type=QgsProcessingParameterNumber.Double, defaultValue=-0.1))
    self.addParameter(QgsProcessingParameterFileDestination("OUTPUT", "New GeoPackage", "GeoPackage (*.gpkg)"))

  def processAlgorithm(self, parameters, context, feedback):
    sections = self.parameterAsVectorLayer(parameters, "SECTIONS", context)
    contours = self.parameterAsVectorLayer(parameters, "CONTOURS", context)
    rivers = self.parameterAsVectorLayer(parameters, "RIVERS", context)
    exclusions = self.parameterAsLayerList(parameters, "EXCLUSIONS", context)
    layers = [sections, contours, rivers, *exclusions]
    if any(layer is None or not layer.isValid() or not layer.crs().isValid() for layer in layers):
      raise QgsProcessingException("Select valid input layers with defined CRSs.")
    if not exclusions:
      feedback.pushInfo("No exclusion buffer polygons selected; no reservoirs will be removed by polygons.")
    crs = sections.crs()
    if crs.isGeographic() or crs.mapUnits() != QgsUnitTypes.DistanceMeters:
      raise QgsProcessingException("Cross-section CRS must be projected in metres.")
    if any(layer.geometryType() != QgsWkbTypes.LineGeometry for layer in (sections, contours, rivers)) or any(layer.geometryType() != QgsWkbTypes.PolygonGeometry for layer in exclusions):
      raise QgsProcessingException("Sections, contours and rivers must be lines; exclusions must be polygons.")
    if not QgsWkbTypes.hasZ(contours.wkbType()):
      raise QgsProcessingException("Contours must carry Z elevations.")
    if "id" not in sections.fields().names() or "rcl_id" not in sections.fields().names():
      raise QgsProcessingException("Cross-sections need id and rcl_id fields.")
    interval = self.parameterAsDouble(parameters, "CONTOUR_INTERVAL", context)
    side = self.parameterAsDouble(parameters, "SIDE_OFFSET", context)
    if not math.isfinite(interval) or interval <= 0 or not math.isfinite(side) or side == 0:
      raise QgsProcessingException("Contour interval must be positive and side offset nonzero; both must be finite.")
    output = self.parameterAsFileOutput(parameters, "OUTPUT", context)
    if not output.lower().endswith(".gpkg") or os.path.exists(output):
      raise QgsProcessingException("Choose a new .gpkg filename; existing files are never overwritten.")
    check_cancel(feedback)

    def spatial_data(layer_list):
      spatial_index = QgsSpatialIndex()
      geometries = {}
      for layer in layer_list:
        transform = QgsCoordinateTransform(layer.crs(), crs, context.transformContext())
        for index, feature in enumerate(layer.getFeatures()):
          if index % 256 == 0:
            check_cancel(feedback)
          geometry = QgsGeometry(feature.geometry())
          if geometry.isNull() or geometry.isEmpty():
            continue
          try:
            geometry.transform(transform)
          except Exception as exc:
            raise QgsProcessingException(f"Could not transform {layer.name()}: {exc}") from exc
          item = QgsFeature()
          item.setId(len(geometries))
          item.setGeometry(geometry)
          spatial_index.addFeature(item)
          geometries[item.id()] = xy(geometry)
      return spatial_index, geometries

    contour_index = QgsSpatialIndex()
    contour_data = {}
    contour_transform = QgsCoordinateTransform(contours.crs(), crs, context.transformContext())
    for index, feature in enumerate(contours.getFeatures()):
      if index % 256 == 0:
        check_cancel(feedback)
      geometry = QgsGeometry(feature.geometry())
      if geometry.isNull() or geometry.isEmpty():
        continue
      if QgsWkbTypes.isMultiType(geometry.wkbType()):
        raise QgsProcessingException("Contours must be single LineStringZ geometries.")
      z_values = [vertex.z() for vertex in geometry.vertices()]
      if not z_values or not all(math.isfinite(value) for value in z_values):
        raise QgsProcessingException("Contour has missing or nonfinite Z.")
      geometry.transform(contour_transform)
      item = QgsFeature()
      item.setId(len(contour_data))
      item.setGeometry(geometry)
      contour_index.addFeature(item)
      contour_data[item.id()] = (xy(geometry), max(z_values))
    river_index, river_data = spatial_data([rivers])
    exclusion_index, exclusion_data = spatial_data(exclusions)

    candidates = defaultdict(list)
    skipped_sections = 0
    for index, section in enumerate(sections.getFeatures()):
      check_cancel(feedback)
      if section.geometry().isNull() or section.geometry().isEmpty():
        continue
      section_id = section["id"]
      reach_id = section["rcl_id"]
      if section_id is None or reach_id is None:
        raise QgsProcessingException("Section id and rcl_id must be non-null.")
      section_geom = xy(section.geometry())
      if section_geom.geom_type != "LineString":
        raise QgsProcessingException("Cross-sections must be single lines.")
      offset = side_offset_line(section_geom, side)
      if offset.is_empty:
        skipped_sections += 1
        feedback.pushWarning(f"Skipped section {section_id}: zero-length or unusable side offset.")
        continue
      for contour_id in contour_index.intersects(section.geometry().boundingBox()):
        contour, elevation = contour_data[contour_id]
        if not section_geom.intersects(contour):
          continue
        intersection = section_geom.intersection(contour)
        intersection_points = parts(intersection, "Point")
        if len(intersection_points) < 2:
          continue
        crossing_crest = crest_between_crossings(section_geom, intersection_points)
        if contour.is_ring:
          try:
            pieces = parts(split(Polygon(contour), section_geom), "Polygon")
          except Exception as exc:
            raise QgsProcessingException(f"Could not split ring contour for section {section_id}: {exc}") from exc
        else:
          try:
            line_pieces = parts(split(contour, section_geom), "LineString")
          except Exception as exc:
            raise QgsProcessingException(f"Could not split contour for section {section_id}: {exc}") from exc
          pieces = []
          for line in line_pieces:
            endpoints = [shapely.geometry.Point(line.coords[0]), shapely.geometry.Point(line.coords[-1])]
            if len(intersection_points) == 2 and all(any(endpoint.equals(point) for point in intersection_points) for endpoint in endpoints):
              polygon = Polygon(line)
              if polygon.is_valid and not polygon.is_empty:
                pieces.append(polygon)
        for polygon in pieces:
          if not polygon.is_valid or polygon.is_empty or not polygon.intersects(offset):
            continue
          crest = crossing_crest if len(intersection_points) == 2 else section_geom.intersection(polygon)
          crest_lines = parts(crest, "LineString")
          if not crest_lines:
            continue
          crest = shapely.union_all(crest_lines)
          candidates[int(section_id)].append((int(reach_id), elevation, polygon, crest))
      feedback.setProgress(min(75, 75 * (index + 1) / max(sections.featureCount(), 1)))

    rows, crest_rows = [], []
    excluded = perched = combined_levels = 0
    for cp_id, group in candidates.items():
      check_cancel(feedback)
      by_elevation = defaultdict(list)
      for item in group:
        by_elevation[item[1]].append(item)
      previous_area = 0.0
      for elevation in sorted(by_elevation):
        level = by_elevation[elevation]
        if len(level) > 1:
          combined_levels += 1
        reach_ids = {item[0] for item in level}
        if len(reach_ids) != 1:
          raise QgsProcessingException(f"Project {cp_id} has conflicting river IDs at elevation {elevation}.")
        reach_id = next(iter(reach_ids))
        # Union same-level pieces before area and LAG-equivalent volume calculation.
        polygon = shapely.union_all([item[2] for item in level])
        crest = shapely.union_all([item[3] for item in level])
        if polygon.is_empty or crest.is_empty or crest.length == 0:
          continue
        area = polygon.area
        volume = math.floor((previous_area + area) / 2 * interval + 0.5)
        previous_area = area  # Match SQL: calculate before exclusion and river filtering.
        box = qgeom(polygon).boundingBox()
        if any(polygon.intersects(exclusion_data[key]) for key in exclusion_index.intersects(box)):
          excluded += 1
          continue
        if not any(polygon.intersects(river_data[key]) for key in river_index.intersects(box)):
          perched += 1
          continue
        if polygon.geom_type == "Polygon":
          polygon = MultiPolygon([polygon])
        if crest.geom_type == "LineString":
          crest = MultiLineString([crest])
        attributes = [len(rows) + 1, reach_id, cp_id, elevation, math.floor(area + 0.5), crest.length, volume]
        rows.append((attributes, polygon))
        crest_rows.append((attributes, crest))

    schema = fields()
    staging = os.path.join(os.path.dirname(os.path.abspath(output)), f".candidate_reservoirs_{uuid.uuid4().hex}.gpkg")
    try:
      check_cancel(feedback)
      write_layer(staging, "cand_reservoirs", schema, QgsWkbTypes.MultiPolygon, crs, context, rows, False)
      check_cancel(feedback)
      write_layer(staging, "cand_reservoir_crests", schema, QgsWkbTypes.MultiLineString, crs, context, crest_rows, True)
      check_cancel(feedback)
      if os.path.exists(output):
        raise QgsProcessingException("Output appeared during processing; refusing to overwrite it.")
      os.rename(staging, output)
    finally:
      for suffix in ("", "-wal", "-shm", "-journal"):
        path = staging + suffix
        if os.path.exists(path):
          os.unlink(path)
    feedback.pushInfo(f"Reservoirs: {len(rows)}; excluded by polygons: {excluded}; without river intersection: {perched}; skipped sections: {skipped_sections}; combined project/elevation levels: {combined_levels}.")
    feedback.setProgress(100)
    if context.project() is not None:
      for name in ("cand_reservoirs", "cand_reservoir_crests"):
        context.addLayerToLoadOnCompletion(f"{output}|layername={name}", QgsProcessingContext.LayerDetails(name, context.project(), "OUTPUT"))
    return {"OUTPUT": output}
