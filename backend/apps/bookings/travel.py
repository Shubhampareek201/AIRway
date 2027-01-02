"""Optional conservative point-to-point travel buffer; no live GPS or paid routing."""
from datetime import timedelta
from math import isfinite

from django.conf import settings

from apps.core.coverage import distance_meters


def travel_conflict(requested_intervals, address, occupied_intervals, other_address):
    speed = settings.AIRWAY_TRAVEL_SPEED_KMH
    if not speed or not address or not other_address or address.pk == other_address.pk:
        return False
    distance = distance_meters(address.latitude, address.longitude, other_address.latitude, other_address.longitude)
    # No change to the existing eligibility decision for missing pins.
    if not isfinite(distance):
        return False
    travel_time = timedelta(hours=distance * settings.AIRWAY_TRAVEL_ROUTE_FACTOR / (speed * 1000))
    for start, end in requested_intervals:
        for other_start, other_end in occupied_intervals:
            if end <= other_start and other_start - end < travel_time:
                return True
            if other_end <= start and start - other_end < travel_time:
                return True
    return False
