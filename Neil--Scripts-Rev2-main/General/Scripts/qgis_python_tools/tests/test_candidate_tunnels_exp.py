"""Synthetic tests for 22.1 EXP; no database connection or production inputs."""
import importlib.util
import math
import os
from pathlib import Path
import tempfile
import unittest

os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")
from qgis.core import (QgsApplication, QgsFeature, QgsGeometry, QgsProcessingContext,
                       QgsProcessingFeedback, QgsVectorLayer, QgsWkbTypes)
from shapely.geometry import Point, LineString, Polygon, box
from shapely.strtree import STRtree
import shapely
from osgeo import ogr

SCRIPT = Path(__file__).resolve().parents[1] / "22.1 calc cand_tunnels (EXP).py"
spec = importlib.util.spec_from_file_location("tunnels_exp", SCRIPT)
tool = importlib.util.module_from_spec(spec)
spec.loader.exec_module(tool)


class Feedback(QgsProcessingFeedback):
  def __init__(self):
    super().__init__()
    self.messages = []

  def pushInfo(self, message):
    self.messages.append(message)


def settings():
  return {"SURGE_FACTOR": 1.2, "CONTOUR_INTERVAL": 10, "MAX_DETOUR": 2,
          "MAX_ENTRY": 500, "MAX_NODES": 2000, "MAX_CHECKS": 1000000}


def terrain(detour=False):
  y = 7 if detour else 5
  return tool.Terrain([
    (110, LineString([(3, 0), (3, 5), (7, y), (9, y), (15, 5), (15, 0)])),
    (100, LineString([(3, 4), (7, 4), (9, 4), (15, 4)]))])


def layer(uri, rows):
  result = QgsVectorLayer(uri, "test", "memory")
  assert result.isValid(), uri
  features = []
  for attrs, wkt in rows:
    feature = QgsFeature(result.fields())
    feature.setAttributes(attrs)
    if wkt:
      feature.setGeometry(QgsGeometry.fromWkt(wkt))
    features.append(feature)
  result.dataProvider().addFeatures(features)
  result.updateExtents()
  return result


class RoutingTests(unittest.TestCase):
  def setUp(self):
    self.feedback = Feedback()

  def solve(self, start=(0, 0), end=(10, 0), band=None, budget=100, upper=None, **kwargs):
    if band is None:
      band = box(4, -1, 6, 1)
    if upper is None:
      upper = LineString([start, (4, 1), (6, 1), end])
    return tool.shortest_route(Point(start), Point(end), band, upper, [], STRtree([]),
                              budget, kwargs.get("max_nodes", 2000),
                              kwargs.get("max_checks", 1000000), self.feedback)

  def test_direct_skips_graph(self):
    route, status, stats = self.solve(band=box(4, -2, 6, 0))
    self.assertEqual(status, "straight")  # Boundary contact is permitted.
    self.assertEqual(stats["nodes"], 0)
    self.assertEqual(stats["settled"], 0)
    self.assertEqual(stats["edge_checks"], 1)
    self.assertEqual(route.length, 10)

  def test_band_shortest_path(self):
    route, status, stats = self.solve()
    self.assertEqual(status, "rerouted")
    self.assertFalse(route.relate_pattern(box(4, -1, 6, 1), "T********"))
    self.assertAlmostEqual(route.length, 2 * math.sqrt(17) + 2)
    self.assertGreater(stats["settled"], 0)
    self.assertEqual(list(route.coords)[1:-1], [(4, 1), (6, 1)])

  def test_long_edges_not_capped(self):
    route, _, _ = self.solve((0, 0), (4000, 0), box(1800, -100, 2200, 100), 8000,
      LineString([(0, 0), (1800, 100), (2200, 100), (4000, 0)]))
    self.assertTrue(any(math.dist(a, b) > 500 for a, b in zip(route.coords, list(route.coords)[1:])))

  def test_no_route_and_budget(self):
    with self.assertRaisesRegex(tool.RoutingFailure, "no_route"):
      self.solve(upper=LineString([(0, 0), (10, 0)]))
    with self.assertRaisesRegex(tool.RoutingFailure, "length_limit"):
      self.solve(budget=9)
    with self.assertRaisesRegex(tool.RoutingFailure, "no_route"):
      self.solve(budget=10)

  def test_limits_are_not_reported_as_no_route(self):
    with self.assertRaisesRegex(tool.RoutingFailure, "node_limit"):
      self.solve(max_nodes=2)
    with self.assertRaisesRegex(tool.RoutingFailure, "edge_check_limit"):
      self.solve(max_checks=1)

  def test_candidate_straight_and_detour(self):
    for detour in (False, True):
      tunnel, penstock, level, status, stats, direct, length = tool.route_candidate(
        box(0, 4, 1, 6), 90, Point(20, 5), 0, terrain(detour), [], STRtree([]), settings(), self.feedback)
      self.assertEqual(level, 110)
      self.assertEqual(status, "rerouted" if detour else "straight")
      self.assertEqual(tuple(tunnel.coords[0]), tuple(penstock.coords[0]))
      self.assertEqual(tunnel.coords[-1][2], 90)
      self.assertEqual(penstock.coords[-1][2], 0)
      self.assertTrue(tunnel.has_z)
      self.assertGreaterEqual(length, direct)
      if not detour:
        self.assertEqual(stats["nodes"], 0)

  def test_band_orientation_and_elevation_selection(self):
    original = terrain(True)
    expected, _ = original.band(110, 10, Point(3, 5), Point(15, 5), self.feedback)
    for reverse_upper, reverse_lower in ((True, False), (False, True), (True, True)):
      contours = list(zip(original.levels, original.lines))
      for i, reverse in enumerate((reverse_upper, reverse_lower)):
        if reverse:
          contours[i] = (contours[i][0], LineString(list(contours[i][1].coords)[::-1]))
      # A second nearby upper contour must not replace the required lower one.
      contours.append((110, LineString([(3, 5.1), (15, 5.1)])))
      band, upper = tool.Terrain(contours).band(110, 10, Point(3, 5), Point(15, 5), self.feedback)
      self.assertTrue(band.equals(expected))
      self.assertEqual(upper.coords[0], (3, 5))
      self.assertEqual(upper.coords[-1], (15, 5))

  def test_missing_disconnected_and_invalid_bands(self):
    upper = terrain(True).lines[0]
    for contours, reason in (
      ([(110, upper)], "missing_lower_contour"),
      ([(110, upper), (100, LineString([(3, 6), (15, 6)]))], "invalid_band"),
      ([(110, upper), (100, LineString([(8, 0), (8, 1)]))], "degenerate_band"),
      ([(110, LineString([(3, 0), (3, 10)])),
        (110, LineString([(15, 0), (15, 10)])), (100, LineString([(3, 4), (15, 4)]))],
        "disconnected_or_ambiguous_upper_contour")):
      with self.subTest(reason=reason), self.assertRaisesRegex(tool.RoutingFailure, reason):
        tool.Terrain(contours).band(110, 10, Point(3, 5), Point(15, 5), self.feedback)

  def test_entry_limit_and_missing_contour(self):
    config = settings()
    config["MAX_ENTRY"] = 1
    with self.assertRaisesRegex(tool.RoutingFailure, "entry_connector_limit"):
      tool.route_candidate(box(0, 4, 1, 6), 90, Point(20, 5), 0, terrain(),
                           [], STRtree([]), config, self.feedback)
    config = settings()
    config["SURGE_FACTOR"] = 1.5
    with self.assertRaisesRegex(tool.RoutingFailure, "missing_surge_contour"):
      tool.route_candidate(box(0, 4, 1, 6), 90, Point(20, 5), 0, terrain(),
                           [], STRtree([]), config, self.feedback)

  def test_single_crossing_is_bounded_entry_only(self):
    data = tool.Terrain([(110, LineString([(15, 0), (15, 10)]))])
    result = tool.route_candidate(box(0, 4, 1, 6), 90, Point(20, 5), 0, data,
                                  [], STRtree([]), settings(), self.feedback)
    self.assertEqual(result[3], "straight")
    self.assertEqual(result[4]["nodes"], 0)
    self.assertEqual(result[5], result[6])
    config = settings()
    config["MAX_ENTRY"] = 10
    with self.assertRaisesRegex(tool.RoutingFailure, "entry_connector_limit"):
      tool.route_candidate(box(0, 4, 1, 6), 90, Point(20, 5), 0, data,
                           [], STRtree([]), config, self.feedback)

  def test_river_blocked_direct_reroutes(self):
    river = LineString([(5, -1), (5, 1)])
    upper = LineString([(0, 0), (4, 3), (6, 3), (10, 0)])
    route, status, _ = tool.shortest_route(Point(0, 0), Point(10, 0), box(0, -3, 10, -2), upper,
      [river], STRtree([river]), 30, 2000, 1000000, self.feedback)
    self.assertEqual(status, "rerouted")
    self.assertFalse(route.crosses(river))

  def test_cancel(self):
    self.feedback.cancel()
    with self.assertRaisesRegex(Exception, "cancelled"):
      self.solve()

  def test_empty_output_and_cancelled_write(self):
    from qgis.core import QgsCoordinateReferenceSystem
    crs = QgsCoordinateReferenceSystem("EPSG:29874")
    with tempfile.TemporaryDirectory() as directory:
      path = os.path.join(directory, "empty.gpkg")
      tool.CandidateTunnelsSurgeExperimental.write_output(path, [], crs, QgsProcessingContext(), self.feedback)
      dataset = ogr.Open(path)
      self.assertEqual(dataset.GetLayerByName("cand_tunnels").GetFeatureCount(), 0)
      dataset = None
      self.feedback.cancel()
      cancelled = os.path.join(directory, "cancelled.gpkg")
      with self.assertRaisesRegex(Exception, "cancelled"):
        tool.CandidateTunnelsSurgeExperimental.write_output(cancelled, [], crs, QgsProcessingContext(), self.feedback)
      self.assertFalse(os.path.exists(cancelled))
      self.assertFalse(any(name.startswith(".tunnel_exp_") for name in os.listdir(directory)))

  def test_processing_output_and_existing_file(self):
    algorithm = tool.CandidateTunnelsSurgeExperimental()
    algorithm.initAlgorithm()
    self.assertNotIn("COVERAGE", [p.name() for p in algorithm.parameterDefinitions()])
    projects = layer("PointZ?crs=EPSG:29874&field=id:integer&field=q_d:double",
      [([1493, 20], "POINT Z (0 5 90)"), ([860, 20], "POINT Z (20 5 0)")])
    reservoirs = layer("Polygon?crs=EPSG:29874&field=id:integer&field=cp_id:integer&field=res_z:double",
      [([1, 1493, 90], box(0, 4, 1, 6).wkt)])
    data = terrain(True)
    contours = layer("LineString?crs=EPSG:29874&field=elev:double",
      [([elev], geom.wkt) for elev, geom in zip(data.levels, data.lines)])
    rivers = layer("LineString?crs=EPSG:29874", [([], "LINESTRING (0 0, 0 10)")])
    design = layer("None?field=intd_m:double&field=xa_m2:double&field=sh_a_m2:double&field=lin_a_m2:double&field=reb_t_m2:double",
      [([3, 10, 2, 2, 1], None)])
    params = {"PROJECTS": projects, "RESERVOIRS": reservoirs, "CONTOURS": contours,
              "RIVERS": rivers, "DESIGN": design}
    for definition in algorithm.parameterDefinitions():
      if isinstance(definition, tool.QgsProcessingParameterNumber):
        params[definition.name()] = definition.defaultValue()
    with tempfile.TemporaryDirectory() as directory:
      params["OUTPUT"] = os.path.join(directory, "experiment.gpkg")
      result = algorithm.processAlgorithm(params, QgsProcessingContext(), self.feedback)
      # OGR readback avoids QGIS's pooled provider retaining a Windows file lock.
      output = ogr.Open(result["OUTPUT"])
      self.assertIsNone(output.GetLayerByName("tunnel_bands"))
      output_layer = output.GetLayerByName("cand_tunnels")
      self.assertEqual(output_layer.GetFeatureCount(), 1)
      self.assertEqual(output_layer.GetSpatialRef().GetAuthorityCode(None), "29874")
      feature = output_layer.GetNextFeature()
      self.assertEqual(feature.GetField("route_status"), "rerouted")
      self.assertEqual(feature.GetField("cr_id"), 1)
      self.assertGreater(feature.GetField("route_plan_m"), feature.GetField("direct_plan_m"))
      self.assertTrue(shapely.from_wkt(feature.GetField("penstock_geom")).has_z)
      geom = shapely.from_wkb(bytes(feature.GetGeometryRef().ExportToWkb()))
      self.assertTrue(geom.has_z)
      length = sum(math.dist(a, b) for a, b in zip(geom.coords, list(geom.coords)[1:]))
      unit = (10*117 + 2*284 + 2*406 + 1738) * 1.5
      self.assertEqual(feature.GetField("tunnel_usd"), tool.pg_round(tool.pg_round(length) * unit))
      feature = output_layer = output = None
      with self.assertRaisesRegex(Exception, "existing files"):
        algorithm.processAlgorithm(params, QgsProcessingContext(), self.feedback)

      # Exercise the optional layer through the real Processing entry point.
      params["SAVE_BANDS"] = True
      cases = (("rerouted", terrain(True), 2000, None, True),
               ("straight", terrain(False), 2000, None, True),
               ("limit", terrain(True), 2, "node_limit", True),
               ("missing", tool.Terrain([(110, data.lines[0])]), 2000, "missing_lower_contour", False),
               ("invalid", tool.Terrain([(110, data.lines[0]),
                 (100, LineString([(3, 6), (15, 6)]))]), 2000, "invalid_band", True))
      for label, source, max_nodes, reason, has_geometry in cases:
        with self.subTest(label=label):
          params["OUTPUT"] = os.path.join(directory, label + ".gpkg")
          params["MAX_NODES"] = max_nodes
          params["CONTOURS"] = layer("LineString?crs=EPSG:29874&field=elev:double",
            [([elev], geom.wkt) for elev, geom in zip(source.levels, source.lines)])
          algorithm.processAlgorithm(params, QgsProcessingContext(), self.feedback)
          dataset = ogr.Open(params["OUTPUT"])
          self.assertEqual(dataset.GetLayerByName("cand_tunnels").GetFeatureCount(), 0 if reason else 1)
          bands = dataset.GetLayerByName("tunnel_bands")
          self.assertEqual(bands.GetFeatureCount(), 1)
          self.assertEqual(bands.GetSpatialRef().GetAuthorityCode(None), "29874")
          feature = bands.GetNextFeature()
          for field, value in (("cp1_id", 1493), ("cp2_id", 860), ("cr_id", 1),
                               ("upper_elev", 110), ("lower_elev", 100)):
            self.assertEqual(feature.GetField(field), value)
          self.assertEqual(feature.GetField("route_status"), "rejected" if reason else label)
          self.assertEqual(feature.GetField("rejection_reason"), reason)
          self.assertEqual(feature.GetGeometryRef() is not None and
                           not feature.GetGeometryRef().IsEmpty(), has_geometry)
          if has_geometry:
            actual = shapely.from_wkb(bytes(feature.GetGeometryRef().ExportToWkb()))
            self.assertEqual(actual.geom_type, "Polygon")
            self.assertFalse(actual.has_z)
            if label == "invalid":
              self.assertFalse(actual.is_valid)
            else:
              expected, _ = source.band(110, 10, Point(3, 5), Point(15, 5), self.feedback)
              self.assertTrue(actual.equals(expected))
          feature = bands = dataset = None

  def test_optional_empty_bands_and_cancelled_publication(self):
    from qgis.core import QgsCoordinateReferenceSystem
    crs = QgsCoordinateReferenceSystem("EPSG:29874")
    with tempfile.TemporaryDirectory() as directory:
      path = os.path.join(directory, "empty_bands.gpkg")
      tool.CandidateTunnelsSurgeExperimental.write_output(path, [], crs, QgsProcessingContext(), self.feedback, [])
      dataset = ogr.Open(path)
      self.assertEqual(dataset.GetLayerByName("tunnel_bands").GetFeatureCount(), 0)
      self.assertEqual(dataset.GetLayerByName("cand_tunnels").GetFeatureCount(), 0)
      dataset = None

      class CancelAfterBand(Feedback):
        calls = 0
        def isCanceled(self):
          self.calls += 1
          return self.calls > 1  # After writing the band, before publishing both layers.

      cancelled = os.path.join(directory, "cancelled_bands.gpkg")
      with self.assertRaisesRegex(Exception, "cancelled"):
        tool.CandidateTunnelsSurgeExperimental.write_output(cancelled, [], crs,
          QgsProcessingContext(), CancelAfterBand(),
          [([1493, 860, 1, 110, 100, "rejected", "node_limit"], box(0, 0, 1, 1))])
      self.assertFalse(os.path.exists(cancelled))
      self.assertFalse(any(name.startswith(".tunnel_exp_") for name in os.listdir(directory)))


if __name__ == "__main__":
  app = QgsApplication([], False)
  app.initQgis()
  print("Shapely", shapely.__version__, flush=True)
  unittest.main(verbosity=2)
