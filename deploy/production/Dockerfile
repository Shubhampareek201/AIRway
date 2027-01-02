FROM python:3.13-slim
ENV PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1
WORKDIR /app
COPY backend/requirements.txt backend/requirements-pilot.txt ./
RUN pip install --no-cache-dir -r requirements-pilot.txt
RUN groupadd -g 10001 airway && useradd -u 10001 -g airway --no-create-home airway \
    && mkdir -p /app/staticfiles /app/media /app/private_uploads \
    && chown -R airway:airway /app
COPY --chown=airway:airway backend/ /app/
USER 10001:10001
CMD ["gunicorn", "config.wsgi:application", "--bind", "0.0.0.0:8000", "--workers", "3", "--threads", "2", "--timeout", "90", "--access-logfile", "-"]
