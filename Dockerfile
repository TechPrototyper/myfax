# MyFax-Server. Zwei Varianten:
#   docker build -t myfax .                      -> schlank (PDF, Bilder, Text)
#   docker build --target full -t myfax:full .   -> zusaetzlich LibreOffice (Word/Excel/... -> PDF)
FROM python:3.12-slim AS base
ENV PYTHONUNBUFFERED=1 PIP_NO_CACHE_DIR=1 MYFAX_DATA=/data MYFAX_HOST=0.0.0.0 MYFAX_PORT=8765
RUN useradd --create-home --uid 10001 myfax && mkdir /data && chown myfax /data
WORKDIR /app
COPY pyproject.toml README.md ./
COPY myfax ./myfax
RUN pip install .

FROM base AS full
USER root
RUN apt-get update \
 && apt-get install -y --no-install-recommends libreoffice-writer libreoffice-calc libreoffice-impress fonts-liberation \
 && rm -rf /var/lib/apt/lists/*

FROM base AS slim
USER myfax
VOLUME /data
EXPOSE 8765
HEALTHCHECK --interval=30s --timeout=5s CMD python -c "import urllib.request,sys; urllib.request.urlopen('http://127.0.0.1:8765/v1/health', timeout=4)" || exit 1
CMD ["faxd", "run"]
