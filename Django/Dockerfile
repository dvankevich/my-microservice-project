# This stage installs build dependencies and compiles Python packages.
# It will be discarded in the final image, keeping only the compiled packages.
FROM python:3.13-slim-trixie AS builder

# Install system packages required to build Python packages.
RUN apt-get update --yes --quiet && apt-get install --yes --quiet --no-install-recommends \
    build-essential \
    libpq-dev \
    libjpeg62-turbo-dev \
    zlib1g-dev \
    libwebp-dev \
    && rm -rf /var/lib/apt/lists/* \
    && python -m venv /opt/venv

ENV PATH="/opt/venv/bin:$PATH"

# Upgrade pip and install the project requirements (includes gunicorn>=23.0).
COPY requirements.txt /
RUN pip install --no-cache-dir --upgrade pip \
    && pip install --no-cache-dir -r /requirements.txt


# RUNTIME STAGE
# Use an official Python runtime based on Debian 13 "trixie" as a parent image.
FROM python:3.13-slim-trixie AS runtime

# Upgrade base OS packages, install runtime dependencies, and remove vulnerable bundled setuptools wheel.
RUN apt-get update --yes --quiet \
    && apt-get upgrade --yes --quiet --no-install-recommends \
    && apt-get install --yes --quiet --no-install-recommends \
        libpq5 \
        libjpeg62-turbo \
        libwebp7 \
    && rm -rf /var/lib/apt/lists/* \
    && /usr/local/bin/pip install --no-cache-dir --root-user-action=ignore --disable-pip-version-check --upgrade pip \
    && rm -f /usr/local/lib/python3.13/ensurepip/_bundled/setuptools-*.whl

# Add user that will be used in the container.
RUN useradd wagtail

# Port used by this container to serve HTTP.
EXPOSE 8000

# Set environment variables.
ENV PYTHONUNBUFFERED=1 \
    PORT=8000 \
    PATH="/opt/venv/bin:$PATH" \
    DJANGO_SETTINGS_MODULE=mysite.settings.docker

# Copy the virtual environment from the builder stage.
COPY --from=builder /opt/venv /opt/venv

# Use /app folder as a directory where the source code is stored.
WORKDIR /app

# Create media directory and set correct ownership
RUN mkdir -p /app/media && chown wagtail:wagtail /app/media

# Set this directory to be owned by the "wagtail" user.
RUN chown wagtail:wagtail /app

# Copy the source code of the project into the container.
COPY --chown=wagtail:wagtail . .

# Copy and prepare entrypoint
COPY entrypoint.sh /app/entrypoint.sh
RUN chmod +x /app/entrypoint.sh && chown wagtail:wagtail /app/entrypoint.sh

# Use user "wagtail" to run the build commands below and the server itself.
USER wagtail

# Collect static files using temporary build-only environment variables.
RUN SECRET_KEY="build-time-secret-key-not-for-production" \
    POSTGRES_DB=build \
    POSTGRES_USER=build \
    POSTGRES_PASSWORD=build \
    POSTGRES_HOST=localhost \
    ALLOWED_HOSTS="*" \
    python manage.py collectstatic --noinput --clear

CMD ["/app/entrypoint.sh"]
