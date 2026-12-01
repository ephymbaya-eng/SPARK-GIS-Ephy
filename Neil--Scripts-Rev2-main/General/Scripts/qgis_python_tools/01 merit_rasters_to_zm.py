"""QGIS Processing script: MERIT river reaches from UPA and elevation."""

import math
import os
import tempfile
from collections import OrderedDict

import numpy as np
from osgeo import gdal
import psycopg2
from psycopg2 import sql
from psycopg2.extras import execute_values
from qgis.PyQt.QtCore import QVariant
from qgis.core import (
  QgsCoordinateReferenceSystem, QgsCoordinateTransform, QgsDistanceArea,
  QgsFeature, QgsField, QgsFields, QgsGeometry,
  QgsLineString, QgsPoint, QgsPointXY, QgsProcessing, QgsProcessingAlgorithm,
  QgsProcessingContext, QgsProcessingException, QgsProcessingParameterFileDestination,
  QgsProcessingParameterBoolean, QgsProcessingParameterNumber, QgsProcessingParameterRasterLayer,
  QgsProcessingParameterString, QgsProcessingParameterVectorLayer, QgsSpatialIndex,
  QgsUnitTypes, QgsVectorFileWriter, QgsVectorLayer, QgsWkbTypes,
)


def check_cancel(feedback):
  if feedback.isCanceled():
    raise QgsProcessingException("Processing cancelled.")


def upload_reaches(path, source_crs, context, feedback, host, port, database, user, schema, dry_run):
  layer = QgsVectorLayer(path + "|layername=riv_cl_merged", "staged reaches", "ogr")
  if not layer.isValid():
    raise QgsProcessingException("Cannot reopen the staged reaches for PostgreSQL upload.")
  try:
    connection = psycopg2.connect(host=host, port=port, dbname=database,
                                  user=user, connect_timeout=10)
  except psycopg2.Error as exc:
    raise QgsProcessingException(f"PostgreSQL connection failed: {exc}") from exc
  try:
    with connection:
      with connection.cursor() as cursor:
        cursor.execute("SELECT has_schema_privilege(%s, 'USAGE')", (schema,))
        if not cursor.fetchone()[0]:
          raise QgsProcessingException(f"Database user lacks USAGE on schema {schema}.")
        cursor.execute("""SELECT column_name, column_default, is_identity
                          FROM information_schema.columns
                          WHERE table_schema = %s AND table_name = 'riv_cl_merged'""", (schema,))
        columns = {row[0]: row[1:] for row in cursor.fetchall()}
        if not {"id", "geom", "length_2d"}.issubset(columns):
          raise QgsProcessingException(f"{schema}.riv_cl_merged must exist with id, geom and length_2d columns.")
        if columns["id"][0] is None and columns["id"][1] != "YES":
          raise QgsProcessingException(f"{schema}.riv_cl_merged.id needs a default or identity sequence.")
        cursor.execute("SELECT has_table_privilege(%s, 'SELECT, INSERT')", (f"{schema}.riv_cl_merged",))
        if not cursor.fetchone()[0]:
          raise QgsProcessingException(f"Database user needs SELECT and INSERT on {schema}.riv_cl_merged.")
        cursor.execute(sql.SQL("SELECT ST_SRID(geom) FROM {}.riv_cl_merged WHERE geom IS NOT NULL LIMIT 1").format(sql.Identifier(schema)))
        row = cursor.fetchone()
        existing_srid = row[0] if row else None
        if existing_srid == 0:
          raise QgsProcessingException("Existing river geometries have SRID 0; set their CRS first.")
        authority = source_crs.authid().upper()
        target_srid = existing_srid or (int(authority.split(":", 1)[1]) if authority.startswith("EPSG:") else 0)
        if target_srid <= 0:
          raise QgsProcessingException("An empty river table needs a raster CRS with an EPSG code.")
        target_crs = QgsCoordinateReferenceSystem.fromEpsgId(target_srid)
        if not target_crs.isValid() or target_crs.isGeographic() or target_crs.mapUnits() != QgsUnitTypes.DistanceMeters:
          raise QgsProcessingException("River target CRS must use projected metre coordinates for length_2d.")
        transform = QgsCoordinateTransform(source_crs, target_crs, context.transformContext())
        insert = sql.SQL("INSERT INTO {}.riv_cl_merged (length_2d, geom) VALUES %s").format(sql.Identifier(schema)).as_string(connection)
        batch = []
        count = 0
        total = max(layer.featureCount(), 1)
        for feature in layer.getFeatures():
          if count % 250 == 0:
            check_cancel(feedback)
          geometry = QgsGeometry(feature.geometry())
          geometry.transform(transform)
          if geometry.isNull() or geometry.isEmpty() or not QgsWkbTypes.hasZ(geometry.wkbType()) or not QgsWkbTypes.hasM(geometry.wkbType()):
            raise QgsProcessingException("Generated river reach is not a valid ZM line.")
          length = float(feature["length_2d"])
          if not math.isfinite(length) or length <= 0:
            raise QgsProcessingException("Generated river reach has invalid 2D length.")
          batch.append((length, psycopg2.Binary(bytes(geometry.asWkb())), target_srid))
          count += 1
          if len(batch) == 250:
            if not dry_run:
              execute_values(cursor, insert, batch, template="(%s, ST_SetSRID(ST_GeomFromWKB(%s), %s))", page_size=250)
            batch.clear()
          feedback.setProgress(90 + 9 * count / total)
        if batch and not dry_run:
          execute_values(cursor, insert, batch, template="(%s, ST_SetSRID(ST_GeomFromWKB(%s), %s))", page_size=250)
        check_cancel(feedback)
    return count, target_srid
  except psycopg2.Error as exc:
    raise QgsProcessingException(f"PostgreSQL river upload failed; transaction rolled back: {exc}") from exc
  finally:
    connection.close()


def route_cells(cells, feedback):
  """Map (row, col) to downstream cell. Values are (x, y, z, m)."""
  downstream = {}
  incoming = dict.fromkeys(cells, 0)
  total = max(len(cells), 1)
  for index, (key, value) in enumerate(cells.items()):
    if index % 4096 == 0:
      check_cancel(feedback)
      feedback.setProgress(50 + 20 * index / total)
    row, col = key
    candidates = []
    for dr in (-1, 0, 1):
      for dc in (-1, 0, 1):
        neighbour = (row + dr, col + dc)
        other = cells.get(neighbour)
        if other is not None and other[3] > value[3]:
          candidates.append(neighbour)
    target = min(candidates, key=lambda k: (-cells[k][3], cells[k][2], k)) if candidates else None
    downstream[key] = target
    if target is not None:
      incoming[target] += 1
  return downstream, incoming


def trace_reaches(downstream, incoming, feedback):
  """Yield each directed edge once, sharing vertices at confluences."""
  for index, start in enumerate(downstream):
    if index % 4096 == 0:
      check_cancel(feedback)
    if incoming[start] == 1 or downstream[start] is None:
      continue
    path = [start]
    target = downstream[start]
    while target is not None:
      if len(path) % 4096 == 0:
        check_cancel(feedback)
      path.append(target)
      if incoming[target] != 1:
        break
      target = downstream[target]
    yield path


def has_free_endpoint(path, downstream, incoming):
  start, end = path[0], path[-1]
  return incoming[start] == 0 or (incoming[end] == 1 and downstream[end] is None)


def merge_main_watercourses(paths, cells, feedback):
  """Join the largest-UPA incoming branch through each retained junction."""
  by_start = {path[0]: index for index, path in enumerate(paths)}
  by_end = {}
  for index, path in enumerate(paths):
    if index % 4096 == 0:
      check_cancel(feedback)
    by_end.setdefault(path[-1], []).append(index)
  successor = {}
  continued = set()
  for junction, outgoing in by_start.items():
    candidates = by_end.get(junction, ())
    if not candidates:
      continue
    # The shared junction has the same M for every branch. Compare the final
    # upstream vertex instead; row/column break exact UPA ties reproducibly.
    main = max(candidates, key=lambda index: (
      cells[paths[index][-2]][3],
      -paths[index][-2][0], -paths[index][-2][1],
    ))
    successor[main] = outgoing
    continued.add(outgoing)
  for index, path in enumerate(paths):
    if index in continued:
      continue
    merged = list(path)
    current = index
    while current in successor:
      check_cancel(feedback)
      current = successor[current]
      merged.extend(paths[current][1:])
    yield merged


class RasterReader:
  """Band-1 reader, respecting mask, NoData, scale/offset; bounded block cache."""

  def __init__(self, layer):
    self.dataset = gdal.Open(layer.source(), gdal.GA_ReadOnly)
    if self.dataset is None:
      raise QgsProcessingException("Cannot open raster with GDAL: " + layer.name())
    self.band = self.dataset.GetRasterBand(1)
    self.width, self.height = self.dataset.RasterXSize, self.dataset.RasterYSize
    self.transform = self.dataset.GetGeoTransform()
    self.inverse = gdal.InvGeoTransform(self.transform)
    if self.inverse is None:
      raise QgsProcessingException("Raster has a non-invertible grid transform.")
    self.scale = self.band.GetScale()
    self.offset = self.band.GetOffset()
    self.scale = 1.0 if self.scale is None else self.scale
    self.offset = 0.0 if self.offset is None else self.offset
    self.cache = OrderedDict()

  def block(self, col, row, width, height):
    raw = self.band.ReadAsArray(col, row, width, height)
    mask = self.band.GetMaskBand().ReadAsArray(col, row, width, height)
    if raw is None or mask is None:
      raise QgsProcessingException("Failed to read raster block.")
    valid = (mask != 0) & np.isfinite(raw)
    nodata = self.band.GetNoDataValue()
    if nodata is not None:
      valid &= raw != nodata
    values = raw.astype(np.float64) * self.scale + self.offset
    valid &= np.isfinite(values)
    return values, valid

  def sample(self, x, y):
    colf, rowf = gdal.ApplyGeoTransform(self.inverse, x, y)
    col, row = math.floor(colf), math.floor(rowf)
    if not (0 <= col < self.width and 0 <= row < self.height):
      return None
    key = (col // 256 * 256, row // 256 * 256)
    if key not in self.cache:
      left, top = key
      self.cache[key] = self.block(left, top, min(256, self.width - left), min(256, self.height - top))
      if len(self.cache) > 32:
        self.cache.popitem(last=False)
    self.cache.move_to_end(key)
    values, valid = self.cache[key]
    r, c = row - key[1], col - key[0]
    return float(values[r, c]) if valid[r, c] else None


class MeritRastersToZm(QgsProcessingAlgorithm):
  def name(self):
    return "merit_rasters_to_zm"

  def displayName(self):
    return "MERIT rasters to ZM river reaches (script 01)"

  def group(self):
    return "SPARK-GIS Python tools"

  def groupId(self):
    return "spark_gis_python"

  def createInstance(self):
    return MeritRastersToZm()

  def shortHelpString(self):
    return (
      "Select mosaicked_upa_merit, clipped_mosaicked_elv_merit and a polygon mask "
      "such as a catchment boundary. Band 1 is used. "
      "UPA >= 42 means 42 km² for standard MERIT, NOT 42 cells. Z is elevation "
      "in input units; M is upstream area. Output is a new LineStringZM GeoPackage. "
      "Routing is approximate: each retained cell connects to the eight-neighbour "
      "cell with the highest strictly greater UPA (ties: lower Z, then row/column). "
      "Nearby channels may connect incorrectly; equal-UPA plateaus stop paths. "
      "No smoothing, gap bridging or elevation conditioning is performed. "
      "Missing elevation excludes a cell. Isolated cells cannot form lines. "
      "A minimum length can remove a short terminal reach when either end is free. "
      "Retained reaches are joined through junctions along the incoming branch "
      "with the largest upstream area immediately before the junction. "
      "Choose a new output filename; existing files are never overwritten. "
      "Optionally append reaches to an existing schema.riv_cl_merged table."
    )

  def initAlgorithm(self, config=None):
    self.addParameter(QgsProcessingParameterRasterLayer("UPA", "Upstream area raster (mosaicked_upa_merit)"))
    self.addParameter(QgsProcessingParameterRasterLayer("ELEVATION", "Elevation raster (clipped_mosaicked_elv_merit)"))
    self.addParameter(QgsProcessingParameterVectorLayer("MASK", "Mask area (polygon layer)", [QgsProcessing.TypeVectorPolygon]))
    self.addParameter(QgsProcessingParameterNumber("THRESHOLD", "Minimum upstream area (km² for MERIT)", type=QgsProcessingParameterNumber.Double, defaultValue=42, minValue=0))
    self.addParameter(QgsProcessingParameterNumber("MIN_STANDALONE_LENGTH", "Minimum length for a reach with a free endpoint (metres; 0 disables)", type=QgsProcessingParameterNumber.Double, defaultValue=100, minValue=0))
    self.addParameter(QgsProcessingParameterBoolean("UPLOAD", "Upload reaches to PostgreSQL", defaultValue=False))
    self.addParameter(QgsProcessingParameterString("HOST", "PostgreSQL host", defaultValue="SMMYKLLSV001"))
    self.addParameter(QgsProcessingParameterNumber("PORT", "PostgreSQL port", type=QgsProcessingParameterNumber.Integer, defaultValue=5432, minValue=1, maxValue=65535))
    self.addParameter(QgsProcessingParameterString("DATABASE", "PostgreSQL database", defaultValue="postgres"))
    self.addParameter(QgsProcessingParameterString("USER", "PostgreSQL user", defaultValue="smec_gis"))
    self.addParameter(QgsProcessingParameterString("SCHEMA", "Existing schema containing riv_cl_merged", defaultValue="tutoh"))
    self.addParameter(QgsProcessingParameterBoolean("DRY_RUN", "Validate and count only (do not insert)", defaultValue=True))
    self.addParameter(QgsProcessingParameterFileDestination("OUTPUT", "ZM river reaches", "GeoPackage (*.gpkg)"))

  def processAlgorithm(self, parameters, context, feedback):
    upa_layer = self.parameterAsRasterLayer(parameters, "UPA", context)
    z_layer = self.parameterAsRasterLayer(parameters, "ELEVATION", context)
    mask_layer = self.parameterAsVectorLayer(parameters, "MASK", context)
    for layer in (upa_layer, z_layer):
      if layer is None or not layer.isValid() or not layer.crs().isValid():
        raise QgsProcessingException("Both rasters must be valid and have a defined CRS.")
    if mask_layer is None or not mask_layer.isValid() or not mask_layer.crs().isValid() or mask_layer.geometryType() != QgsWkbTypes.PolygonGeometry:
      raise QgsProcessingException("Select a valid polygon mask with a defined CRS.")
    threshold = self.parameterAsDouble(parameters, "THRESHOLD", context)
    if not math.isfinite(threshold) or threshold < 0:
      raise QgsProcessingException("Threshold must be finite and nonnegative.")
    minimum_standalone_length = self.parameterAsDouble(parameters, "MIN_STANDALONE_LENGTH", context)
    if not math.isfinite(minimum_standalone_length) or minimum_standalone_length < 0:
      raise QgsProcessingException("Minimum terminal reach length must be finite and nonnegative.")
    output = self.parameterAsFileOutput(parameters, "OUTPUT", context)
    if not output.lower().endswith(".gpkg") or os.path.exists(output):
      raise QgsProcessingException("Choose a new output filename ending in .gpkg.")
    upload = self.parameterAsBool(parameters, "UPLOAD", context)
    dry_run = self.parameterAsBool(parameters, "DRY_RUN", context)
    if upload:
      host = self.parameterAsString(parameters, "HOST", context).strip()
      port = self.parameterAsInt(parameters, "PORT", context)
      database = self.parameterAsString(parameters, "DATABASE", context).strip()
      user = self.parameterAsString(parameters, "USER", context).strip()
      schema = self.parameterAsString(parameters, "SCHEMA", context).strip()
      if not all((host, database, user, schema)) or not 1 <= port <= 65535:
        raise QgsProcessingException("Host, port, database, user and existing schema are required for upload.")
    feedback.pushWarning("Approximate two-raster routing: nearby streams may connect incorrectly and UPA plateaus terminate paths.")
    check_cancel(feedback)
    upa, elevation = RasterReader(upa_layer), RasterReader(z_layer)
    transform = QgsCoordinateTransform(upa_layer.crs(), z_layer.crs(), context.transformContext())
    mask_transform = QgsCoordinateTransform(mask_layer.crs(), upa_layer.crs(), context.transformContext())
    mask_index = QgsSpatialIndex()
    mask_geometries = {}
    for feature in mask_layer.getFeatures():
      check_cancel(feedback)
      geometry = QgsGeometry(feature.geometry())
      if geometry.isNull() or geometry.isEmpty():
        continue
      try:
        geometry.transform(mask_transform)
      except Exception as exc:
        raise QgsProcessingException(f"Mask coordinate transformation failed: {exc}") from exc
      if not geometry.isGeosValid():
        raise QgsProcessingException("Mask contains an invalid polygon; repair it before running.")
      entry = QgsFeature()
      entry.setId(len(mask_geometries))
      entry.setGeometry(geometry)
      mask_index.addFeature(entry)
      mask_geometries[entry.id()] = geometry
    if not mask_geometries:
      raise QgsProcessingException("Mask contains no nonempty polygons.")
    cells = {}
    invalid_upa = below = outside_mask = missing_z = 0
    total = upa.width * upa.height
    processed = 0
    for top in range(0, upa.height, 256):
      for left in range(0, upa.width, 256):
        check_cancel(feedback)
        width, height = min(256, upa.width - left), min(256, upa.height - top)
        values, valid = upa.block(left, top, width, height)
        valid &= values >= 0
        invalid_upa += int(np.count_nonzero(~valid))
        below += int(np.count_nonzero(valid & (values < threshold)))
        rows, cols = np.nonzero(valid & (values >= threshold))
        for index, (r, c) in enumerate(zip(rows, cols)):
          if index % 4096 == 0:
            check_cancel(feedback)
          row, col = top + int(r), left + int(c)
          x, y = gdal.ApplyGeoTransform(upa.transform, col + 0.5, row + 0.5)
          cell_point = QgsGeometry.fromPointXY(QgsPointXY(x, y))
          if not any(mask_geometries[key].intersects(cell_point) for key in mask_index.intersects(cell_point.boundingBox())):
            outside_mask += 1
            continue
          point = transform.transform(QgsPointXY(x, y))
          if not math.isfinite(point.x()) or not math.isfinite(point.y()):
            raise QgsProcessingException("Coordinate transformation returned a nonfinite position.")
          z = elevation.sample(point.x(), point.y())
          if z is None:
            missing_z += 1
            continue
          cells[(row, col)] = (x, y, z, float(values[r, c]))
        processed += width * height
        feedback.setProgress(50 * processed / max(total, 1))
    feedback.pushInfo(f"Retained cells: {len(cells)}; invalid UPA: {invalid_upa}; below threshold: {below}; outside mask: {outside_mask}; missing elevation: {missing_z}.")
    downstream, incoming = route_cells(cells, feedback)

    def status(key):
      if downstream[key] is not None:
        return "junction" if incoming[key] > 1 else "headwater"
      row, col = key
      return "raster_edge" if row in (0, upa.height - 1) or col in (0, upa.width - 1) else "unresolved_interior"

    isolated = sum(incoming[k] == 0 and v is None for k, v in downstream.items())
    unresolved = sum(v is None and status(k) == "unresolved_interior" for k, v in downstream.items())
    feedback.pushInfo(f"Isolated cells omitted from lines: {isolated}; unresolved interior terminal cells (including isolated): {unresolved}.")
    fields = QgsFields()
    fields.append(QgsField("length_2d", QVariant.Double))
    options = QgsVectorFileWriter.SaveVectorOptions()
    options.driverName = "GPKG"
    options.layerName = "riv_cl_merged"
    options.layerOptions = ["FID=id"]
    options.fileEncoding = "UTF-8"
    distance = QgsDistanceArea()
    distance.setSourceCrs(upa_layer.crs(), context.transformContext())
    distance.setEllipsoid("WGS84")
    # Stage in the output directory; publish only after successfully closing the writer.
    handle, staging = tempfile.mkstemp(prefix=".merit_zm_", suffix=".gpkg", dir=os.path.dirname(os.path.abspath(output)))
    os.close(handle)
    os.unlink(staging)
    writer = None
    count = 0
    short_terminal = 0
    paths = []
    for traced, path in enumerate(trace_reaches(downstream, incoming, feedback), 1):
      check_cancel(feedback)
      if has_free_endpoint(path, downstream, incoming) and minimum_standalone_length > 0:
        geometry = QgsGeometry(QgsLineString([QgsPoint(*cells[k]) for k in path]))
        if distance.measureLength(geometry) < minimum_standalone_length:
          short_terminal += 1
          continue
      paths.append(path)
      if traced % 4096 == 0:
        feedback.setProgress(min(79, 70 + 9 * traced / max(len(cells), 1)))
    try:
      writer = QgsVectorFileWriter.create(staging, fields, QgsWkbTypes.LineStringZM, upa_layer.crs(), context.transformContext(), options)
      if writer.hasError() != QgsVectorFileWriter.NoError:
        raise QgsProcessingException(writer.errorMessage())
      for path in merge_main_watercourses(paths, cells, feedback):
        check_cancel(feedback)
        geometry = QgsGeometry(QgsLineString([QgsPoint(*cells[k]) for k in path]))
        count += 1
        feature = QgsFeature(fields)
        feature.setGeometry(geometry)
        feature.setAttributes([distance.measureLength(geometry)])
        if not writer.addFeature(feature):
          raise QgsProcessingException(writer.lastError())
        feedback.setProgress(min(89, 80 + 9 * count / max(len(paths), 1)))
      if not writer.flushBuffer():
        raise QgsProcessingException(writer.lastError())
      del writer
      writer = None
      check_cancel(feedback)
      if os.path.exists(output):
        raise QgsProcessingException("Output appeared during processing; refusing to overwrite it.")
      os.rename(staging, output)
    finally:
      if writer is not None:
        del writer
      for suffix in ("", "-wal", "-shm", "-journal"):
        temporary = staging + suffix
        if os.path.exists(temporary):
          os.unlink(temporary)
    feedback.pushInfo(f"Wrote {count} merged ZM watercourses to {output}; removed {short_terminal} short reaches with a free endpoint.")
    if upload:
      uploaded, target_srid = upload_reaches(output, upa_layer.crs(), context, feedback,
                                             host, port, database, user, schema, dry_run)
      action = "Validated" if dry_run else "Appended"
      feedback.pushInfo(f"{action} {uploaded} LineStringZM reaches for {schema}.riv_cl_merged (SRID {target_srid}).")
    else:
      feedback.pushInfo("PostgreSQL upload was disabled; no database rows were inserted.")
    feedback.setProgress(100)
    if context.project() is not None:
      context.addLayerToLoadOnCompletion(output, QgsProcessingContext.LayerDetails("MERIT river reaches ZM", context.project(), "OUTPUT"))
    return {"OUTPUT": output}
