"""Experimental reservoir/surge routing: direct first, lazy Dijkstra if blocked.

Plan screening only: exclude the lower-ground band constructed as in SQL 26.2.
The reservoir-entry prefix is explicitly exempt from the surge terrain threshold,
bounded by MAX_ENTRY. Z is interpolated by chainage, not hydraulically designed.
No database writes. Python 22 is independent and unchanged.
"""

import heapq
import math
import os
import uuid
from collections import Counter

import shapely
from shapely.geometry import Point, LineString, Polygon, box
from shapely.ops import nearest_points, substring, unary_union
from shapely.strtree import STRtree
from qgis.PyQt.QtCore import QVariant
from qgis.core import (
  QgsCoordinateTransform, QgsFeature, QgsField, QgsFields, QgsGeometry,
  QgsProcessing, QgsProcessingAlgorithm, QgsProcessingContext,
  QgsProcessingException, QgsProcessingParameterBoolean, QgsProcessingParameterFileDestination,
  QgsProcessingParameterNumber, QgsProcessingParameterVectorLayer,
  QgsUnitTypes, QgsVectorFileWriter, QgsWkbTypes,
)


class RoutingFailure(Exception):
  """A candidate-specific failure, distinct from a processing/input error."""


def check_cancel(feedback):
  if feedback.isCanceled():
    raise QgsProcessingException("Processing cancelled; no output published.")


def parts(geom):
  return list(geom.geoms) if hasattr(geom, "geoms") else [geom]


def pg_round(value):
  return math.floor(value + 0.5) if value >= 0 else math.ceil(value - 0.5)


def profile(line, start_z, end_z):
  """Constant grade along actual plan chainage; returns LineStringZ."""
  coords = list(line.coords)
  distance, result = 0.0, []
  if line.length <= 0:
    raise RoutingFailure("zero_length_tunnel")
  for index, (x, y) in enumerate(coords):
    if index:
      distance += math.dist(coords[index - 1][:2], (x, y))
    result.append((x, y, start_z + (end_z - start_z) * distance / line.length))
  return LineString(result)


def indexed_crosses(line, rivers, tree):
  return any(line.crosses(rivers[int(i)]) for i in tree.query(line))


def shortest_route(start, finish, band, upper, rivers, river_tree, budget,
                   max_nodes, max_checks, feedback):
  """Exact Dijkstra on retained boundary vertices; visibility tested on demand.

  No edge-distance cap. A settled/unsettled pair is tested at most once, so no
  adjacency table or quadratic edge cache is stored. Limits fail explicitly.
  """
  check_cancel(feedback)
  stats = {"nodes": 0, "edge_checks": 0, "settled": 0}

  def valid(a, b):
    stats["edge_checks"] += 1
    if stats["edge_checks"] > max_checks:
      raise RoutingFailure("edge_check_limit")
    if stats["edge_checks"] % 128 == 0:
      check_cancel(feedback)
    edge = LineString([a, b])
    return not edge.relate_pattern(band, "T********") and not indexed_crosses(edge, rivers, river_tree)

  a, b = tuple(start.coords[0][:2]), tuple(finish.coords[0][:2])
  if band.contains(start) or band.contains(finish):
    raise RoutingFailure("endpoint_inside_band")
  if start.distance(finish) > budget:
    raise RoutingFailure("length_limit")
  if a == b:
    return start, "straight", stats
  if valid(a, b):
    return LineString([a, b]), "straight", stats

  points = {a, b}
  # SQL 26.2: upper-contour nodes only, filtered by the total length budget.
  for coord in upper.coords:
    point = tuple(coord[:2])
    if math.dist(a, point) + math.dist(point, b) <= budget:
      points.add(point)
      if len(points) > max_nodes:
        raise RoutingFailure("node_limit")
  points = [a, b] + sorted(points - {a, b})
  stats["nodes"] = len(points)
  distance = [math.inf] * len(points)
  parent, settled, queue = {}, set(), [(0.0, 0)]
  distance[0] = 0.0
  while queue:
    check_cancel(feedback)
    cost, current = heapq.heappop(queue)
    if current in settled:
      continue
    settled.add(current)
    stats["settled"] += 1
    if current == 1:  # Destination settled, not merely discovered.
      path = [1]
      while path[-1] != 0:
        path.append(parent[path[-1]])
      return LineString([points[i] for i in reversed(path)]), "rerouted", stats
    for target, point in enumerate(points):
      if target in settled:
        continue
      trial = cost + math.dist(points[current], point)
      if trial >= distance[target] or trial + math.dist(point, b) > budget:
        continue
      if valid(points[current], point):
        distance[target], parent[target] = trial, current
        heapq.heappush(queue, (trial, target))
  raise RoutingFailure("no_route_in_search_area")


class Terrain:
  """Indexed contour lines; construct one local exclusion band per candidate."""

  def __init__(self, contours):
    self.levels = [level for level, _ in contours]
    self.lines = [line for _, line in contours]
    self.by_level = {}
    for level, line in contours:
      self.by_level.setdefault(level, []).append(line)
    self.level_trees = {level: STRtree(lines) for level, lines in self.by_level.items()}

  def surge_lines(self, level, query):
    if level not in self.by_level:
      raise RoutingFailure("missing_surge_contour")
    return [self.by_level[level][int(i)] for i in self.level_trees[level].query(query)]

  def band(self, level, interval, start, finish, feedback, diagnostic=None):
    """26.2: upper substring, reversed lower substring, straight end closures.

    Select one feature at EACH elevation (not two nearest across both levels).
    Orient both substrings start-to-finish, independent of stored line direction.
    Reject invalid rings instead of repairing them into a different exclusion.
    Closed contours use the non-wrapping substring, as in ST_LineSubstring.
    """
    check_cancel(feedback)
    upper_lines = [line for line in self.surge_lines(level, LineString([start, finish]))
                   if line.distance(start) < 1e-7 and line.distance(finish) < 1e-7]
    if len(upper_lines) != 1:
      raise RoutingFailure("disconnected_or_ambiguous_upper_contour")
    lower_level = level - interval
    if lower_level not in self.by_level:
      raise RoutingFailure("missing_lower_contour")
    lower_lines = self.by_level[lower_level]
    lower = lower_lines[int(self.level_trees[lower_level].nearest(start))]
    upper = upper_lines[0]
    upper_geom = substring(upper, upper.project(start), upper.project(finish))
    lower_geom = substring(lower, lower.project(start), lower.project(finish))
    if upper_geom.geom_type != "LineString" or lower_geom.geom_type != "LineString":
      raise RoutingFailure("degenerate_band")
    band_geom = Polygon(list(upper_geom.coords) + list(lower_geom.coords)[::-1])
    if diagnostic is not None:
      diagnostic["band"] = band_geom  # Preserve the original, even if invalid.
    if not band_geom.is_valid or band_geom.area <= 0:
      raise RoutingFailure("invalid_band")
    return band_geom, upper_geom


def route_candidate(reservoir, res_z, cp2, cp2_z, terrain, rivers, river_tree,
                    settings, feedback, diagnostic=None):
  """Preserve SQL 22.1 surge point and reservoir endpoint; reroute main section."""
  reservoir_point = nearest_points(cp2, reservoir)[1]
  guide = LineString([cp2, reservoir_point])
  if guide.length <= 0:
    raise RoutingFailure("zero_length_guide")
  level = math.ceil((cp2_z + settings["SURGE_FACTOR"] * (res_z - cp2_z)) /
                    settings["CONTOUR_INTERVAL"]) * settings["CONTOUR_INTERVAL"]
  if diagnostic is not None:
    diagnostic.update(upper_elev=level, lower_elev=level - settings["CONTOUR_INTERVAL"])
  hits = [line.intersection(guide) for line in terrain.surge_lines(level, guide)]
  hits = [hit for hit in hits if not hit.is_empty]
  if not hits:
    raise RoutingFailure("missing_guide_intersection")
  surge = nearest_points(cp2, unary_union(hits))[1]
  reservoir_point = nearest_points(surge, reservoir)[1]
  direct = LineString([reservoir_point, surge])
  penstock_plan = surge.distance(cp2)
  full_budget = settings["MAX_DETOUR"] * (direct.length + penstock_plan)
  tunnel_budget = full_budget - penstock_plan
  if direct.length <= 0:
    raise RoutingFailure("zero_length_tunnel")
  # Exempt only the prefix up to the FIRST MSC crossing from the reservoir.
  crossings = unary_union([line.intersection(direct)
                           for line in terrain.surge_lines(level, direct)])
  if crossings.is_empty:
    raise RoutingFailure("missing_entry")
  entry = nearest_points(reservoir_point, crossings)[1]
  entry_length = reservoir_point.distance(entry)
  if entry_length > settings["MAX_ENTRY"]:
    raise RoutingFailure("entry_connector_limit")
  connector = LineString([reservoir_point, entry])
  if indexed_crosses(connector, rivers, river_tree):
    raise RoutingFailure("entry_crosses_river")
  # A single crossing leaves no main section; the bounded entry remains exempt.
  if entry.equals(surge):
    main, status = entry, "straight"
    stats = {"nodes": 0, "edge_checks": 0, "settled": 0}
    band = Polygon()
  else:
    band, upper = terrain.band(level, settings["CONTOUR_INTERVAL"], entry, surge, feedback, diagnostic)
    main, status, stats = shortest_route(
      entry, surge, band, upper, rivers, river_tree, tunnel_budget - entry_length,
      int(settings["MAX_NODES"]), int(settings["MAX_CHECKS"]), feedback)
  coords = [tuple(reservoir_point.coords[0])] + list(main.coords)
  coords = [coord for i, coord in enumerate(coords) if i == 0 or coord != coords[i - 1]]
  routed = LineString(coords)
  if not routed.is_simple or main.relate_pattern(band, "T********") or indexed_crosses(routed, rivers, river_tree):
    raise RoutingFailure("final_geometry_check")
  if routed.length + penstock_plan > full_budget + 1e-7:
    raise RoutingFailure("length_limit")
  tunnel = profile(LineString(list(routed.coords)[::-1]), level, res_z)
  penstock = LineString([(surge.x, surge.y, level), (cp2.x, cp2.y, cp2_z)])
  return tunnel, penstock, level, status, stats, direct.length, routed.length


class CandidateTunnelsSurgeExperimental(QgsProcessingAlgorithm):
  def name(self):
    return "candidate_tunnels_surge_exp"

  def displayName(self):
    return "Candidate tunnels (22.1 EXP: Dijkstra fallback)"

  def group(self):
    return "SPARK-GIS Python tools"

  def groupId(self):
    return "spark_gis_python"

  def createInstance(self):
    return CandidateTunnelsSurgeExperimental()

  def shortHelpString(self):
    return ("Experimental SQL 22.1 reservoir/surge candidates. Direct main tunnels first; "
            "Dijkstra only if blocked. Excludes the surge-to-lower-contour band (SQL 26.2). "
            "Entry prefix is exempt from surge terrain screening, limited by MAX_ENTRY. "
            "Z is a linear-chainage screening profile, not an engineering design. "
            "Writes only accepted candidates to cand_tunnels in a new GeoPackage. "
            "Optionally save accepted/rejected candidate diagnostics in tunnel_bands. "
            "Penstock/adjusted geometry attributes are WKT Z. No database writes.")

  def initAlgorithm(self, config=None):
    for key, label, kind in (
      ("PROJECTS", "Candidate projects (id, q_d, PointZ)", QgsProcessing.TypeVectorPoint),
      ("RESERVOIRS", "Reservoirs (id, cp_id, res_z)", QgsProcessing.TypeVectorPolygon),
      ("CONTOURS", "Project contours (elev)", QgsProcessing.TypeVectorLine),
      ("RIVERS", "River reaches", QgsProcessing.TypeVectorLine),
    ):
      self.addParameter(QgsProcessingParameterVectorLayer(key, label, [kind]))
    self.addParameter(QgsProcessingParameterVectorLayer("DESIGN", "Tunnel diameter/material lookup"))
    for key, label, default in (
      ("MAX_DISTANCE", "Maximum project distance (m)", 10000),
      ("RIVER_DISTANCE", "Maximum source distance to river (m)", 1),
      ("MIN_HEAD", "Minimum gross head (exclusive, m)", 10),
      ("MIN_GRADIENT", "Minimum head / project distance (exclusive)", 0.01),
      ("VELOCITY", "Maximum tunnel velocity (m/s)", 3),
      ("DIAMETER_STEP", "Diameter increment (m)", 0.5),
      ("MIN_DIAMETER", "Minimum internal diameter (m)", 2.5),
      ("SURGE_FACTOR", "Surge factor on reservoir head", 1.2),
      ("CONTOUR_INTERVAL", "Surge contour interval (m)", 10),
      ("MAX_DETOUR", "Maximum total plan length / direct tunnel-plus-penstock length", 2),
      ("MAX_ENTRY", "Maximum unverified reservoir-entry connector (m)", 500),
      ("MAX_NODES", "Maximum fallback nodes per candidate", 2000),
      ("MAX_CHECKS", "Maximum visibility checks per candidate", 1000000),
      ("CP1_ID", "Only cp1 ID (0 = all)", 0), ("CP2_ID", "Only cp2 ID (0 = all)", 0),
      ("EXCAVATION_RATE", "Excavation (USD/m3)", 117),
      ("SHOTCRETE_RATE", "Shotcrete (USD/m3)", 284),
      ("LINING_RATE", "Lining (USD/m3)", 406),
      ("REBAR_RATE", "Rebar (USD/t)", 1738), ("COST_UPLIFT", "Cost uplift", 1.5),
    ):
      self.addParameter(QgsProcessingParameterNumber(key, label,
        type=QgsProcessingParameterNumber.Double, defaultValue=default))
    self.addParameter(QgsProcessingParameterBoolean(
      "SAVE_BANDS", "Save band polygons for troubleshooting", defaultValue=False))
    self.addParameter(QgsProcessingParameterFileDestination("OUTPUT", "New GeoPackage", "GeoPackage (*.gpkg)"))

  def processAlgorithm(self, parameters, context, feedback):
    keys = ("PROJECTS", "RESERVOIRS", "CONTOURS", "RIVERS", "DESIGN")
    layers = {key: self.parameterAsVectorLayer(parameters, key, context) for key in keys}
    if any(layer is None or not layer.isValid() for layer in layers.values()):
      raise QgsProcessingException("Select all five valid input layers.")
    crs = layers["PROJECTS"].crs()
    if not crs.isValid() or crs.isGeographic() or crs.mapUnits() != QgsUnitTypes.DistanceMeters:
      raise QgsProcessingException("Project CRS must be projected in metres.")
    required = {"PROJECTS": ("id", "q_d"), "RESERVOIRS": ("id", "cp_id", "res_z"),
                "CONTOURS": ("elev",), "RIVERS": (),
                "DESIGN": ("intd_m", "xa_m2", "sh_a_m2", "lin_a_m2", "reb_t_m2")}
    for key, fields in required.items():
      if any(field not in layers[key].fields().names() for field in fields):
        raise QgsProcessingException(f"{key} requires {fields}.")
    settings = {p.name(): self.parameterAsDouble(parameters, p.name(), context)
                for p in self.parameterDefinitions() if isinstance(p, QgsProcessingParameterNumber)}
    if any(not math.isfinite(v) or v < 0 for v in settings.values()):
      raise QgsProcessingException("Numeric parameters must be finite and nonnegative.")
    if any(settings[k] <= 0 for k in ("MAX_DISTANCE", "VELOCITY", "DIAMETER_STEP", "CONTOUR_INTERVAL")):
      raise QgsProcessingException("Distances, velocity and intervals must be positive.")
    if settings["MAX_DETOUR"] < 1 or settings["SURGE_FACTOR"] <= 1 or settings["MAX_NODES"] < 2 or settings["MAX_CHECKS"] < 1:
      raise QgsProcessingException("Detour >= 1, surge factor > 1, nodes >= 2 and checks >= 1 required.")
    for key in ("MAX_NODES", "MAX_CHECKS", "CP1_ID", "CP2_ID"):
      if settings[key] != int(settings[key]):
        raise QgsProcessingException(f"{key} must be a whole number.")
    output = self.parameterAsFileOutput(parameters, "OUTPUT", context)
    if not output.lower().endswith(".gpkg") or os.path.exists(output):
      raise QgsProcessingException("Choose a new .gpkg filename; existing files are not overwritten.")

    def number(feature, field):
      try:
        value = float(feature[field])
      except (TypeError, ValueError):
        raise QgsProcessingException(f"Missing/invalid {field} in feature {feature.id()}.")
      if not math.isfinite(value):
        raise QgsProcessingException(f"Nonfinite {field} in feature {feature.id()}.")
      return value

    def geometry(feature, layer):
      check_cancel(feedback)
      if not layer.crs().isValid():
        raise QgsProcessingException(f"Undefined CRS: {layer.name()}.")
      geom = QgsGeometry(feature.geometry())
      geom.transform(QgsCoordinateTransform(layer.crs(), crs, context.transformContext()))
      result = shapely.from_wkb(bytes(geom.asWkb()))
      if result.is_empty or not result.is_valid:
        raise QgsProcessingException(f"Invalid/empty geometry in {layer.name()}, feature {feature.id()}.")
      return result

    projects, seen = [], set()
    for f in layers["PROJECTS"].getFeatures():
      point = geometry(f, layers["PROJECTS"])
      identity, flow = number(f, "id"), number(f, "q_d")
      if identity != int(identity) or identity in seen or point.geom_type != "Point" or not point.has_z or not math.isfinite(point.z):
        raise QgsProcessingException("Projects require unique integer IDs and finite PointZ geometry.")
      seen.add(identity)
      projects.append((int(identity), shapely.force_2d(point), point.z, flow))
    reservoirs, seen = {}, set()
    for f in layers["RESERVOIRS"].getFeatures():
      geom = shapely.force_2d(geometry(f, layers["RESERVOIRS"]))
      identity, cp_id, z = number(f, "id"), number(f, "cp_id"), number(f, "res_z")
      if identity in seen or identity != int(identity) or cp_id != int(cp_id) or geom.geom_type not in ("Polygon", "MultiPolygon"):
        raise QgsProcessingException("Reservoirs require unique integer IDs, integer cp_id and polygon geometry.")
      seen.add(identity)
      reservoirs.setdefault(int(cp_id), []).append((int(identity), geom, z))
    contours = []
    for f in layers["CONTOURS"].getFeatures():
      geom = shapely.force_2d(geometry(f, layers["CONTOURS"]))
      if geom.geom_type not in ("LineString", "MultiLineString"):
        raise QgsProcessingException("Contours must be line geometries.")
      contours.extend((number(f, "elev"), line) for line in parts(geom))
    terrain = Terrain(contours)
    rivers = [shapely.force_2d(geometry(f, layers["RIVERS"])) for f in layers["RIVERS"].getFeatures()]
    if any(g.geom_type not in ("LineString", "MultiLineString") for g in rivers):
      raise QgsProcessingException("Rivers must be lines.")
    river_tree = STRtree(rivers)
    designs = {}
    for f in layers["DESIGN"].getFeatures():
      check_cancel(feedback)
      values = [number(f, field) for field in required["DESIGN"]]
      if any(value < 0 for value in values) or round(values[0], 9) in designs:
        raise QgsProcessingException("Design diameters must be unique; coefficients must be nonnegative.")
      designs[round(values[0], 9)] = values[1:]
    point_tree = STRtree([p[1] for p in projects])
    rows, counts = [], Counter()
    band_rows = [] if self.parameterAsBool(parameters, "SAVE_BANDS", context) else None
    for index, (cp1_id, cp1, z1, flow) in enumerate(projects):
      check_cancel(feedback)
      if settings["CP1_ID"] and cp1_id != settings["CP1_ID"]:
        continue
      if flow < 0 or not any(cp1.distance(rivers[int(k)]) <= settings["RIVER_DISTANCE"]
        for k in river_tree.query(box(cp1.x - settings["RIVER_DISTANCE"], cp1.y - settings["RIVER_DISTANCE"],
                                     cp1.x + settings["RIVER_DISTANCE"], cp1.y + settings["RIVER_DISTANCE"]))):
        continue
      diameter = math.ceil(math.sqrt(flow / settings["VELOCITY"] / math.pi * 4) /
                           settings["DIAMETER_STEP"]) * settings["DIAMETER_STEP"]
      coefficients = designs.get(round(diameter, 9))
      if diameter < settings["MIN_DIAMETER"] or coefficients is None:
        continue
      radius = settings["MAX_DISTANCE"]
      for key in sorted(point_tree.query(box(cp1.x-radius, cp1.y-radius, cp1.x+radius, cp1.y+radius))):
        cp2_id, cp2, z2, _ = projects[int(key)]
        distance = cp1.distance(cp2)
        head = pg_round(z1 - z2)
        if cp1_id == cp2_id or distance == 0 or distance > radius or head <= settings["MIN_HEAD"]:
          continue
        if (z1 - z2) / distance <= settings["MIN_GRADIENT"] or (settings["CP2_ID"] and cp2_id != settings["CP2_ID"]):
          continue
        for cr_id, reservoir, res_z in reservoirs.get(cp1_id, []):
          check_cancel(feedback)
          if res_z <= z2:
            continue
          diagnostic = {} if band_rows is not None else None
          try:
            tunnel, penstock, level, status, stats, direct_m, routed_m = route_candidate(
              reservoir, res_z, cp2, z2, terrain, rivers, river_tree, settings, feedback, diagnostic)
          except RoutingFailure as error:
            if band_rows is not None:
              band_rows.append(([cp1_id, cp2_id, cr_id, diagnostic.get("upper_elev"),
                diagnostic.get("lower_elev"), "rejected", str(error)], diagnostic.get("band")))
            counts[str(error)] += 1
            feedback.pushInfo(f"{cp1_id}->{cp2_id}, reservoir {cr_id}: {error}")
            continue
          length_3d = sum(math.dist(a, b) for a, b in zip(tunnel.coords, list(tunnel.coords)[1:]))
          unit_cost = sum(c * settings[k] for c, k in zip(coefficients,
            ("EXCAVATION_RATE", "SHOTCRETE_RATE", "LINING_RATE", "REBAR_RATE"))) * settings["COST_UPLIFT"]
          attributes = [len(rows)+1, cp1_id, cp2_id, cr_id, diameter, head,
            pg_round(pg_round(length_3d) * unit_cost), level, status, direct_m, routed_m,
            stats["nodes"], stats["edge_checks"], penstock.wkt,
            tunnel.wkt if status == "rerouted" else None, "linear_chainage; entry_unverified"]
          rows.append((attributes, tunnel))
          counts[status] += 1
          if band_rows is not None:
            band_rows.append(([cp1_id, cp2_id, cr_id, level, level - settings["CONTOUR_INTERVAL"],
              status, None], diagnostic.get("band")))
      feedback.setProgress(90 * (index + 1) / max(len(projects), 1))
    self.write_output(output, rows, crs, context, feedback, band_rows)
    feedback.pushInfo("22.1 EXP: " + "; ".join(f"{key}={value}" for key, value in sorted(counts.items())))
    feedback.setProgress(100)
    if context.project() is not None:
      context.addLayerToLoadOnCompletion(output + "|layername=cand_tunnels",
        QgsProcessingContext.LayerDetails("cand_tunnels", context.project(), "OUTPUT"))
      if band_rows is not None:
        context.addLayerToLoadOnCompletion(output + "|layername=tunnel_bands",
          QgsProcessingContext.LayerDetails("tunnel_bands", context.project(), "OUTPUT"))
    return {"OUTPUT": output}

  @staticmethod
  def write_output(output, rows, crs, context, feedback, band_rows=None):
    fields = QgsFields()
    for name, kind in (
      ("id", QVariant.LongLong), ("cp1_id", QVariant.LongLong), ("cp2_id", QVariant.LongLong),
      ("cr_id", QVariant.LongLong), ("int_d", QVariant.Double), ("tunnel_gh", QVariant.Int),
      ("tunnel_usd", QVariant.LongLong), ("surge_level_m", QVariant.Double),
      ("route_status", QVariant.String), ("direct_plan_m", QVariant.Double), ("route_plan_m", QVariant.Double),
      ("node_count", QVariant.Int), ("edge_checks", QVariant.LongLong),
      ("penstock_geom", QVariant.String), ("adj_tunnel_geom", QVariant.String), ("profile_note", QVariant.String),
    ):
      fields.append(QgsField(name, kind))
    staging = os.path.join(os.path.dirname(os.path.abspath(output)), f".tunnel_exp_{uuid.uuid4().hex}.gpkg")
    def write_layer(name, layer_fields, geometry_type, geometry_name, records, append=False):
      options = QgsVectorFileWriter.SaveVectorOptions()
      options.driverName, options.layerName = "GPKG", name
      options.layerOptions = ["GEOMETRY_NAME=" + geometry_name]
      if append:
        options.actionOnExistingFile = QgsVectorFileWriter.CreateOrOverwriteLayer
      writer = QgsVectorFileWriter.create(staging, layer_fields, geometry_type, crs, context.transformContext(), options)
      try:
        if writer.hasError() != QgsVectorFileWriter.NoError:
          raise QgsProcessingException(writer.errorMessage())
        for attributes, shape in records:
          check_cancel(feedback)
          feature = QgsFeature(layer_fields)
          feature.setAttributes(attributes)
          if shape is not None:
            geom = QgsGeometry()
            geom.fromWkb(shapely.to_wkb(shape))
            feature.setGeometry(geom)
          if not writer.addFeature(feature):
            raise QgsProcessingException(writer.lastError())
        if not writer.flushBuffer():
          raise QgsProcessingException(writer.lastError())
      finally:
        del writer

    try:
      write_layer("cand_tunnels", fields, QgsWkbTypes.LineStringZ, "tunnel_geom", rows)
      if band_rows is not None:
        band_fields = QgsFields()
        for name, kind in (
          ("cp1_id", QVariant.LongLong), ("cp2_id", QVariant.LongLong), ("cr_id", QVariant.LongLong),
          ("upper_elev", QVariant.Double), ("lower_elev", QVariant.Double),
          ("route_status", QVariant.String), ("rejection_reason", QVariant.String),
        ):
          band_fields.append(QgsField(name, kind))
        write_layer("tunnel_bands", band_fields, QgsWkbTypes.Polygon, "band_geom", band_rows, append=True)
      check_cancel(feedback)
      if os.path.exists(output):
        raise QgsProcessingException("Output appeared during processing; refusing to overwrite it.")
      os.rename(staging, output)
    finally:
      for suffix in ("", "-wal", "-shm", "-journal"):
        if os.path.exists(staging + suffix):
          os.unlink(staging + suffix)
