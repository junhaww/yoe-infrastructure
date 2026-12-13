FROM python:3.12-slim

ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1 PIP_NO_CACHE_DIR=1
WORKDIR /srv/app

COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY main.py core.py payments.py ./
COPY static ./static

RUN useradd --system --uid 10001 --no-create-home yoe
USER 10001

EXPOSE 8443
HEALTHCHECK --interval=10s --timeout=2s --retries=3 \
  CMD python -c "import ssl,urllib.request,sys; c=ssl._create_unverified_context(); sys.exit(0 if urllib.request.urlopen('https://127.0.0.1:8443/healthz', timeout=2, context=c).status == 200 else 1)"

# VM 이 1 vCPU 라서 워커 1개. 동기 엔드포인트는 스레드풀에서 동시에 처리된다.
# TLS 는 앱에서 종료한다 (VR LB 는 443 을 TCP 로 통과시킨다). 인증서는 호스트에서 만들어 /tls 로 마운트
CMD ["uvicorn", "main:app", "--host", "0.0.0.0", "--port", "8443", "--workers", "1", "--no-access-log", \
     "--timeout-keep-alive", "5", "--ssl-certfile", "/tls/server.crt", "--ssl-keyfile", "/tls/server.key"]
