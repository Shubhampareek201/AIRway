"""Real coverage fixtures for booking tests that do not exercise routing itself."""
from datetime import time, timedelta

from django.utils import timezone

from apps.accounts.models import User
from apps.workers.models import WorkerProfile, WorkerSchedule, WorkerService


def visit_at_eleven(days=2):
    """A full appointment must fit in a single shift, even during late-night test runs."""
    return timezone.localtime().replace(hour=11, minute=0, second=0, microsecond=0) + timedelta(days=days)


def cover_services(*services, latitude=19.076, longitude=72.8777):
    user, _ = User.objects.get_or_create(phone="+919876500091", defaults={"name": "Coverage professional"})
    worker, created = WorkerProfile.objects.get_or_create(
        user=user,
        defaults=dict(status=WorkerProfile.Status.APPROVED, is_online=True,
                      latitude=latitude, longitude=longitude, gender=WorkerProfile.Gender.MALE),
    )
    if created:
        WorkerSchedule.objects.bulk_create([
            WorkerSchedule(worker=worker, weekday=day, is_active=True,
                           start_time=time(0), end_time=time(23, 59, 59))
            for day in range(7)
        ])
    for service in services:
        WorkerService.objects.get_or_create(worker=worker, service=service)
    return worker
