# Build somewhere with internet access and push to a private registry (ECR or Artifact Registry).
# Single stage on purpose: the app is one standard-library Python file with no dependencies.
FROM python:3.15-slim

ENV PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    PORT=8080

RUN useradd --uid 10001 --no-create-home --shell /usr/sbin/nologin app

WORKDIR /app
COPY app.py .

USER 10001:10001
EXPOSE 8080

# Exec form, so the app is PID 1 and receives SIGTERM directly (graceful shutdown on scale-down).
ENTRYPOINT ["python", "/app/app.py"]
CMD ["serve"]
