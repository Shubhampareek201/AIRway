"""Geographic service-area resolution for customer addresses."""
from math import asin, cos, isfinite, radians, sin, sqrt

from apps.core.models import Zone

WORKER_RADIUS_METERS = 20_000


def valid_pin(latitude, longitude):
    try:
        lat, lng = float(latitude), float(longitude)
        return isfinite(lat) and isfinite(lng) and -90 <= lat <= 90 and -180 <= lng <= 180
    except (ValueError, TypeError, OverflowError):
        return False


def distance_meters(lat1, lng1, lat2, lng2):
    """Great-circle distance. Missing pins must never qualify by default."""
    if not valid_pin(lat1, lng1) or not valid_pin(lat2, lng2):
        return float("inf")
    a, b, c, d = (radians(float(x)) for x in (lat1, lng1, lat2, lng2))
    h = sin((a - c) / 2) ** 2 + cos(a) * cos(c) * sin((b - d) / 2) ** 2
    return 12_742_000 * asin(sqrt(min(1.0, max(0.0, h))))


def worker_in_range(worker, address):
    # Registered profile pin only. Visit tracking belongs to BookingAssignment.
    return distance_meters(
        worker.latitude, worker.longitude, address.latitude, address.longitude,
    ) <= WORKER_RADIUS_METERS


def valid_polygon(geometry):
    if not isinstance(geometry, dict) or geometry.get("type") != "Polygon":
        return False
    rings = geometry.get("coordinates")
    if not isinstance(rings, list) or not rings:
        return False
    for ring in rings:
        if not isinstance(ring, list) or len(ring) < 4 or ring[0] != ring[-1]:
            return False
        if any(not isinstance(pt, (list, tuple)) or len(pt) < 2 or not valid_pin(pt[1], pt[0])
               for pt in ring):
            return False
        if not sum(float(p[0]) * float(q[1]) - float(p[1]) * float(q[0])
                   for p, q in zip(ring, ring[1:])):
            return False
    return True


def _point_in_ring(longitude, latitude, ring):
    """Ray-casting point-in-ring check; GeoJSON coordinates are [lon, lat]."""
    inside = False
    if not isinstance(ring, list) or len(ring) < 4:
        return False
    try:
        points = [(float(point[0]), float(point[1])) for point in ring]
    except (TypeError, ValueError, IndexError):
        return False
    x, y = float(longitude), float(latitude)
    j = len(points) - 1
    for i, (xi, yi) in enumerate(points):
        xj, yj = points[j]
        cross = (x - xi) * (yj - yi) - (y - yi) * (xj - xi)
        if abs(cross) <= 1e-10 and min(xi, xj) - 1e-10 <= x <= max(xi, xj) + 1e-10 and min(yi, yj) - 1e-10 <= y <= max(yi, yj) + 1e-10:
            return True
        if ((yi > y) != (yj > y)):
            crossing_x = (xj - xi) * (y - yi) / ((yj - yi) or 1e-15) + xi
            if x < crossing_x:
                inside = not inside
        j = i
    return inside


def polygon_contains_point(geometry, longitude, latitude):
    """Support GeoJSON Polygon geometry including interior holes."""
    if not valid_pin(latitude, longitude) or not valid_polygon(geometry):
        return False
    coordinates = geometry["coordinates"]
    if not _point_in_ring(longitude, latitude, coordinates[0]):
        return False
    return not any(
        _point_in_ring(longitude, latitude, hole)
        for hole in coordinates[1:]
    )


def active_zones():
    return Zone.objects.filter(
        is_active=True, city__is_active=True, city__booking_enabled=True,
    ).select_related("city")


def zone_configured(zone):
    if zone.boundary == Zone.Boundary.RADIUS:
        return valid_pin(zone.latitude, zone.longitude) and bool(zone.coverage_radius_meters)
    return zone.boundary == Zone.Boundary.POLYGON and valid_polygon(zone.coverage_polygon)


def contains_pin(zone, latitude, longitude):
    if zone.boundary == Zone.Boundary.RADIUS:
        return bool(zone.coverage_radius_meters) and distance_meters(
            zone.latitude, zone.longitude, latitude, longitude,
        ) <= zone.coverage_radius_meters
    return zone.boundary == Zone.Boundary.POLYGON and polygon_contains_point(
        zone.coverage_polygon, longitude, latitude,
    )


def resolve_active_zone(*, latitude, longitude, zones=None):
    """A pin must match exactly one live area. Never guess across overlaps."""
    if not valid_pin(latitude, longitude):
        return None
    match = None
    for zone in active_zones() if zones is None else zones:
        if not zone.is_active or not zone.city.is_active or not zone.city.booking_enabled:
            continue
        if contains_pin(zone, latitude, longitude):
            if match is not None:
                return None
            match = zone
    return match


def resolve_address_zone(address, *, zones=None):
    """Re-evaluate the saved pin. Cached foreign keys can outlive boundary edits."""
    if not address or address.deleted_at:
        return None
    address.zone = resolve_active_zone(
        latitude=address.latitude, longitude=address.longitude, zones=zones,
    )
    return address.zone


def services_in_zone(queryset, zone):
    """An explicit city pause overrides both area lists and worker registration."""
    if not zone or not zone.is_active or not zone.city.is_active or not zone.city.booking_enabled:
        return queryset.none()
    from apps.catalog.models import CityService

    queryset = queryset.filter(is_active=True, category__is_active=True).exclude(
        pk__in=CityService.objects.filter(city=zone.city, is_active=False).values("service_id"),
    )
    if zone.limit_services:
        queryset = queryset.filter(coverage_zones=zone)
    return queryset
