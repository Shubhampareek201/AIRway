#!/usr/bin/env bash
set -euo pipefail
[[ "$DJANGO_SETTINGS_MODULE" == config.pilot && "$AIRWAY_ENV" == pilot ]] || exit 1
python pilot_web.py install
python manage.py migrate --noinput
python manage.py setup_airway_pilot
python manage.py collectstatic --noinput --verbosity 0
# One web instance. Booking maintenance pauses when the free instance sleeps.
python manage.py process_booking_requests --watch &
maintenance=$!
gunicorn config.wsgi:application --bind "0.0.0.0:${PORT:-10000}" --workers 1 --threads 3 --timeout 120 --no-control-socket &
web=$!
trap 'kill "$maintenance" "$web" 2>/dev/null || true' EXIT
trap 'exit 0' INT TERM
wait -n "$maintenance" "$web"
