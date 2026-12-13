FROM python:3.12-slim
ENV PYTHONUNBUFFERED=1 PIP_NO_CACHE_DIR=1 HEALTH_PORT=9101
RUN pip install --no-cache-dir "psycopg[binary]==3.2.3"
COPY watchdog.py alert_logger.py /srv/ops/
# 로그 디렉터리(/var/log/yoe)는 호스트에서 마운트하며 mon install.sh 가 uid 10002 소유로 만든다
RUN useradd --system --uid 10002 --no-create-home ops
USER 10002
WORKDIR /srv/ops
# 감시기(9101)와 경보 기록기(9095)가 같은 이미지를 쓰므로 포트는 환경변수로 받는다
HEALTHCHECK --interval=10s --timeout=3s --retries=3 \
  CMD python -c "import os,urllib.request; urllib.request.urlopen('http://127.0.0.1:%s/' % os.environ['HEALTH_PORT'], timeout=2)"
