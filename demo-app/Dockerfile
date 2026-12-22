# One image, two runtimes: Kubernetes (demo-app/k8s) and Cloud Run (.github/workflows/deploy.yml).
# Build somewhere with internet access and push to a private registry (ECR or Artifact Registry).
# Single stage on purpose: the app is one standard-library Python file with no dependencies.
FROM python:3.13-slim

ENV PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    # Cloud Run overrides PORT at runtime; Kubernetes uses the default.
    PORT=8080

RUN useradd --uid 10001 --no-create-home --shell /usr/sbin/nologin app

WORKDIR /app
COPY app.py .

# Numeric user so Kubernetes can verify runAsNonRoot.
USER 10001:10001
EXPOSE 8080

# No HEALTHCHECK: Cloud Run ignores it and Kubernetes uses probes.
# Exec form, so the app is PID 1 and receives SIGTERM directly (graceful shutdown on scale-down).
ENTRYPOINT ["python", "/app/app.py"]
CMD ["serve"]
