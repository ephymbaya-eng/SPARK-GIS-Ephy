"""Create masked 3D DEM contours in a GeoPackage, with optional PostGIS upload."""

import math
import os
import tempfile
import uuid

from osgeo import gdal, ogr, osr
import psycopg2
from psycopg2 import sql
from psycopg2.extras import execute_values
from qgis.core import (
  QgsCoordinateReferenceSystem, QgsCoordinateTransform, QgsGeometry,
  QgsLineString, QgsPoint, QgsProcessing, QgsProcessingAlgorithm, QgsProcessingException,
  QgsProcessingContext, QgsProcessingParameterBoolean, QgsProcessingParameterFileDestination,
  QgsProcessingParameterNumber, QgsProcessingParameterRasterLayer,
  QgsProcessingParameterString, QgsProcessingParameterVectorLayer, QgsWkbTypes,
)

gdal.UseExceptions()


def check_cancel(feedback):
  if feedback.isCanceled():
    raise QgsProcessingException("Cancelled; no database rows committed.")


def contour_line(ogr_geometry, elevation, transform):
  """Convert an XY contour to a transformed LineStringZ at its elevation."""
  if ogr_geometry is None or ogr.GT_Flatten(ogr_geometry.GetGeometryType()) != ogr.wkbLineString:
    raise QgsProcessingException("GDAL returned a contour that is not a single line.")
  points = [QgsPoint(*ogr_geometry.GetPoint(i)[:2], elevation)
            for i in range(ogr_geometry.GetPointCount())]
  if len(points) < 2:
    raise QgsProcessingException("GDAL returned a contour with fewer than two vertices.")
  geometry = QgsGeometry(QgsLineString(points))
  if transform is not None:
    geometry.transform(transform)
  return geometry


def target_details(cursor, schema):
  cursor.execute("SELECT has_schema_privilege(%s, 'USAGE')", (schema,))
  if not cursor.fetchone()[0]:
    raise QgsProcessingException(f"Database user lacks USAGE on schema {schema}; select an authorised user or grant access.")
  cursor.execute(sql.SQL("SELECT to_regclass({})").format(sql.Literal(f"{schema}.project_contours")))
  if cursor.fetchone()[0] is None:
    raise QgsProcessingException(f"{schema}.project_contours does not exist in the selected database.")
  cursor.execute("SELECT has_table_privilege(%s, 'SELECT, INSERT')", (f"{schema}.project_contours",))
  if not cursor.fetchone()[0]:
    raise QgsProcessingException(f"Database user needs SELECT and INSERT on {schema}.project_contours.")
  cursor.execute("""
    SELECT column_name, data_type, column_default, is_identity
    FROM information_schema.columns
    WHERE table_schema = %s AND table_name = 'project_contours'
  """, (schema,))
  columns = {row[0]: row[1:] for row in cursor.fetchall()}
  if not {"id", "geom", "elev"}.issubset(columns):
    raise QgsProcessingException(f"{schema}.project_contours must already exist with id, geom and elev columns.")
  if columns["id"][1] is None and columns["id"][2] != "YES":
    raise QgsProcessingException(f"{schema}.project_contours.id needs a default or identity sequence; no table changes were made.")
  cursor.execute(sql.SQL("SELECT ST_SRID(geom) FROM {}.project_contours WHERE geom IS NOT NULL LIMIT 1").format(sql.Identifier(schema)))
  row = cursor.fetchone()
  target_srid = row[0] if row else None
  if target_srid == 0:
    raise QgsProcessingException("Existing contour geometries have SRID 0; set their CRS before importing.")
  return columns, target_srid


class CreateProjectContours(QgsProcessingAlgorithm):
  def name(self):
    return "create_project_contours"

  def displayName(self):
    return "Create project contours from DEM (script 02)"

  def group(self):
    return "SPARK-GIS Python tools"

  def groupId(self):
    return "spark_gis_python"

  def createInstance(self):
    return CreateProjectContours()

  def shortHelpString(self):
    return ("Mask a DEM with selected polygons, then generate LineStringZ contours "
            "at multiples of the interval from band 1. Save a temporary or chosen "
            "GeoPackage; optionally append to an existing schema.project_contours table. "
            "Uses libpq credentials (for example pgpass.conf); no password is saved here. "
            "All database inserts commit together, or none do.")

  def initAlgorithm(self, config=None):
    self.addParameter(QgsProcessingParameterRasterLayer("DEM", "Input DEM (band 1)"))
    self.addParameter(QgsProcessingParameterVectorLayer("MASK", "Mask polygon layer (e.g. catchment boundary)", [QgsProcessing.TypeVectorPolygon]))
    self.addParameter(QgsProcessingParameterNumber("INTERVAL", "Contour interval (DEM elevation units)", type=QgsProcessingParameterNumber.Double, defaultValue=10))
    self.addParameter(QgsProcessingParameterBoolean("UPLOAD", "Upload contours to PostgreSQL", defaultValue=False))
    self.addParameter(QgsProcessingParameterString("HOST", "PostgreSQL host", defaultValue="SMMYKLLSV001"))
    self.addParameter(QgsProcessingParameterNumber("PORT", "PostgreSQL port", type=QgsProcessingParameterNumber.Integer, defaultValue=5432, minValue=1, maxValue=65535))
    self.addParameter(QgsProcessingParameterString("DATABASE", "PostgreSQL database", defaultValue="postgres"))
    self.addParameter(QgsProcessingParameterString("USER", "PostgreSQL user", defaultValue="smec_gis"))
    self.addParameter(QgsProcessingParameterString("SCHEMA", "Existing schema containing project_contours", defaultValue="tutoh"))
    self.addParameter(QgsProcessingParameterBoolean("DRY_RUN", "Validate and count only (do not insert)", defaultValue=True))
    self.addParameter(QgsProcessingParameterFileDestination("OUTPUT", "Contours GeoPackage (temporary or saved file)", "GeoPackage (*.gpkg)"))

  def processAlgorithm(self, parameters, context, feedback):
    raster = self.parameterAsRasterLayer(parameters, "DEM", context)
    mask = self.parameterAsVectorLayer(parameters, "MASK", context)
    if raster is None or not raster.isValid() or not raster.crs().isValid():
      raise QgsProcessingException("Select a valid DEM with a defined CRS.")
    if mask is None or not mask.isValid() or not mask.crs().isValid() or mask.geometryType() != QgsWkbTypes.PolygonGeometry:
      raise QgsProcessingException("Select a valid polygon mask with a defined CRS.")
    interval = self.parameterAsDouble(parameters, "INTERVAL", context)
    if not math.isfinite(interval) or interval <= 0:
      raise QgsProcessingException("Contour interval must be finite and positive.")
    host = self.parameterAsString(parameters, "HOST", context).strip()
    database = self.parameterAsString(parameters, "DATABASE", context).strip()
    user = self.parameterAsString(parameters, "USER", context).strip()
    schema = self.parameterAsString(parameters, "SCHEMA", context).strip()
    upload = self.parameterAsBool(parameters, "UPLOAD", context)
    dry_run = self.parameterAsBool(parameters, "DRY_RUN", context)
    port = self.parameterAsInt(parameters, "PORT", context)
    if upload and (not all((host, database, user, schema)) or not 1 <= port <= 65535):
      raise QgsProcessingException("Host, port, database, user and existing schema are required for upload.")
    output = self.parameterAsFileOutput(parameters, "OUTPUT", context)
    if not output.lower().endswith(".gpkg") or os.path.exists(output):
      raise QgsProcessingException("Choose a new temporary or saved .gpkg output; existing files are never overwritten.")
    check_cancel(feedback)
    dataset = gdal.Open(raster.source(), gdal.GA_ReadOnly)
    if dataset is None or dataset.RasterCount != 1:
      raise QgsProcessingException("DEM must be a GDAL-readable single-band raster.")
    band = dataset.GetRasterBand(1)
    if band.GetScale() not in (None, 1) or band.GetOffset() not in (None, 0):
      raise QgsProcessingException("Apply the DEM band scale/offset first; GDAL contouring reads raw band values.")
    nodata = band.GetNoDataValue()
    if nodata is not None and not math.isfinite(nodata):
      raise QgsProcessingException("DEM NoData value must be finite.")

    # A local mask and contour GeoPackage bound memory use while GDAL works.
    with tempfile.TemporaryDirectory(prefix="qgis_project_contours_") as temporary:
      mask_path = os.path.join(temporary, "mask.gpkg")
      masked_path = os.path.join(temporary, "masked_dem.tif")
      contour_path = os.path.join(temporary, "contours.gpkg")
      mask_vector = ogr.GetDriverByName("GPKG").CreateDataSource(mask_path)
      raster_srs = osr.SpatialReference()
      raster_srs.ImportFromWkt(dataset.GetProjection())
      mask_ogr_layer = mask_vector.CreateLayer("mask", srs=raster_srs, geom_type=ogr.wkbMultiPolygon)
      mask_transform = QgsCoordinateTransform(mask.crs(), raster.crs(), context.transformContext())
      mask_count = 0
      for feature in mask.getFeatures():
        check_cancel(feedback)
        geometry = QgsGeometry(feature.geometry())
        if geometry.isNull() or geometry.isEmpty():
          continue
        geometry.transform(mask_transform)
        ogr_geometry = ogr.CreateGeometryFromWkb(bytes(geometry.asWkb()))
        if ogr_geometry is None:
          raise QgsProcessingException("Could not convert a mask polygon to GDAL geometry.")
        item = ogr.Feature(mask_ogr_layer.GetLayerDefn())
        item.SetGeometry(ogr.ForceToMultiPolygon(ogr_geometry))
        if mask_ogr_layer.CreateFeature(item) != ogr.OGRERR_NONE:
          raise QgsProcessingException("Could not write a temporary mask polygon.")
        mask_count += 1
      mask_ogr_layer = None
      mask_vector = None
      if mask_count == 0:
        raise QgsProcessingException("Mask layer contains no nonempty polygons.")
      geotransform = dataset.GetGeoTransform()
      if geotransform[2] != 0 or geotransform[4] != 0:
        raise QgsProcessingException("Rotated DEM grids are not supported by the mask step.")

      def warp_progress(fraction, _message, _data):
        feedback.setProgress(20 * fraction)
        return 0 if feedback.isCanceled() else 1

      try:
        masked = gdal.Warp(
          masked_path, dataset,
          options=gdal.WarpOptions(
            format="GTiff", cutlineDSName=mask_path, cutlineLayer="mask",
            cropToCutline=True, xRes=abs(geotransform[1]), yRes=abs(geotransform[5]),
            targetAlignedPixels=True, resampleAlg="near", outputType=gdal.GDT_Float64,
            dstNodata=-1e308, creationOptions=["COMPRESS=LZW", "TILED=YES"],
            callback=warp_progress,
          ),
        )
      except RuntimeError as exc:
        if feedback.isCanceled():
          raise QgsProcessingException("Cancelled; no database rows committed.") from exc
        raise QgsProcessingException(f"DEM mask failed: {exc}") from exc
      if masked is None:
        raise QgsProcessingException("DEM mask produced no raster.")
      check_cancel(feedback)
      driver = ogr.GetDriverByName("GPKG")
      vector = driver.CreateDataSource(contour_path)
      if vector is None:
        raise QgsProcessingException("Could not create temporary contour GeoPackage.")
      layer = vector.CreateLayer("contours", geom_type=ogr.wkbLineString)
      layer.CreateField(ogr.FieldDefn("elev", ogr.OFTReal))

      def progress(fraction, _message, _data):
        feedback.setProgress(20 + 50 * fraction)
        return 0 if feedback.isCanceled() else 1

      try:
        gdal.ContourGenerate(masked.GetRasterBand(1), interval, 0, [], 1,
                             -1e308, layer, -1, 0, progress)
      except RuntimeError as exc:
        if feedback.isCanceled():
          raise QgsProcessingException("Cancelled; no database rows committed.") from exc
        raise QgsProcessingException(f"DEM contour generation failed: {exc}") from exc
      layer = None
      vector = None
      masked = None
      check_cancel(feedback)
      dataset = None

      staging = os.path.join(os.path.dirname(os.path.abspath(output)),
                             f".project_contours_{uuid.uuid4().hex}.gpkg")
      saved_layer = None
      saved = None
      try:
        saved = ogr.GetDriverByName("GPKG").CreateDataSource(staging)
        if saved is None:
          raise QgsProcessingException("Could not create the contours GeoPackage.")
        saved_layer = saved.CreateLayer("project_contours", srs=raster_srs,
                                        geom_type=ogr.wkbLineString25D, options=["FID=id"])
        if saved_layer is None or saved_layer.CreateField(ogr.FieldDefn("elev", ogr.OFTReal)) != ogr.OGRERR_NONE:
          raise QgsProcessingException("Could not create the contour output layer.")
        input_contours = ogr.Open(contour_path, 0)
        contour_layer = input_contours.GetLayer(0)
        total = contour_layer.GetFeatureCount()
        count = 0
        for feature in contour_layer:
          if count % 250 == 0:
            check_cancel(feedback)
          elevation = float(feature.GetField("elev"))
          if not math.isfinite(elevation):
            raise QgsProcessingException("Generated contour has nonfinite elevation.")
          geometry = contour_line(feature.GetGeometryRef(), elevation, None)
          row = ogr.Feature(saved_layer.GetLayerDefn())
          row.SetField("elev", elevation)
          row.SetGeometry(ogr.CreateGeometryFromWkb(bytes(geometry.asWkb())))
          if saved_layer.CreateFeature(row) != ogr.OGRERR_NONE:
            raise QgsProcessingException("Could not save a LineStringZ contour.")
          count += 1
          if count % 250 == 0:
            feedback.setProgress(70 + 20 * count / max(total, 1))
        contour_layer = None
        input_contours = None
        saved_layer = None
        saved = None
        check_cancel(feedback)
        if os.path.exists(output):
          raise QgsProcessingException("Output appeared during processing; refusing to overwrite it.")
        os.rename(staging, output)
      finally:
        saved_layer = None
        saved = None
        for suffix in ("", "-wal", "-shm", "-journal"):
          path = staging + suffix
          if os.path.exists(path):
            os.unlink(path)

    feedback.pushInfo(f"Wrote {count} LineStringZ contours to {output}.")
    if upload:
      try:
        connection = psycopg2.connect(host=host, port=port, dbname=database,
                                      user=user, connect_timeout=10)
      except psycopg2.Error as exc:
        raise QgsProcessingException(f"PostgreSQL connection failed; contours remain in {output}: {exc}") from exc
      try:
        with connection:
          with connection.cursor() as cursor:
            columns, existing_srid = target_details(cursor, schema)
            authority = raster.crs().authid().upper()
            target_srid = existing_srid or (int(authority.split(":", 1)[1]) if authority.startswith("EPSG:") else 0)
            if target_srid <= 0:
              raise QgsProcessingException("An empty target table needs a DEM CRS with an EPSG code.")
            target_crs = QgsCoordinateReferenceSystem.fromEpsgId(target_srid)
            if not target_crs.isValid() or target_crs.isGeographic():
              raise QgsProcessingException("Target contour CRS must be projected and resolve from its SRID.")
            transform = QgsCoordinateTransform(raster.crs(), target_crs,
                                               context.transformContext())
            elevation_is_integer = columns["elev"][0] in ("smallint", "integer", "bigint")
            source_column = "source" in columns
            table = sql.SQL("{}.project_contours").format(sql.Identifier(schema)).as_string(connection)
            names = "elev, geom, source" if source_column else "elev, geom"
            template = "(%s, ST_SetSRID(ST_GeomFromWKB(%s), %s), %s)" if source_column else "(%s, ST_SetSRID(ST_GeomFromWKB(%s), %s))"
            insert = f"INSERT INTO {table} ({names}) VALUES %s"
            source_name = os.path.basename(raster.source())
            saved = ogr.Open(output, 0)
            saved_layer = saved.GetLayer(0)
            batch = []
            uploaded = 0
            for feature in saved_layer:
              if uploaded % 250 == 0:
                check_cancel(feedback)
              elevation = float(feature.GetField("elev"))
              if elevation_is_integer and abs(elevation - round(elevation)) > 1e-8:
                raise QgsProcessingException("Target elev column is integer but the interval produced a fractional elevation.")
              geometry = QgsGeometry()
              geometry.fromWkb(feature.GetGeometryRef().ExportToWkb())
              geometry.transform(transform)
              row = (elevation, psycopg2.Binary(bytes(geometry.asWkb())), target_srid)
              batch.append((*row, source_name) if source_column else row)
              uploaded += 1
              if len(batch) == 250:
                if not dry_run:
                  execute_values(cursor, insert, batch, template=template, page_size=250)
                batch.clear()
                feedback.setProgress(90 + 9 * uploaded / max(count, 1))
            if batch and not dry_run:
              execute_values(cursor, insert, batch, template=template, page_size=250)
            check_cancel(feedback)
            saved_layer = None
            saved = None
      except psycopg2.Error as exc:
        raise QgsProcessingException(f"PostgreSQL contour insert failed; transaction rolled back: {exc}") from exc
      finally:
        connection.close()
      action = "Validated" if dry_run else "Appended"
      feedback.pushInfo(f"{action} {uploaded} contours for {schema}.project_contours (SRID {target_srid}).")
    else:
      feedback.pushInfo("PostgreSQL upload was disabled; no database rows were inserted.")
    feedback.setProgress(100)
    if context.project() is not None:
      context.addLayerToLoadOnCompletion(output, QgsProcessingContext.LayerDetails("Project contours Z", context.project(), "OUTPUT"))
    return {"OUTPUT": output, "COUNT": count}
