FROM debian:bookworm-slim AS build

ARG FLUTTER_VERSION=3.47.7

RUN apt-get update && apt-get install -y --no-install-recommends \
        curl ca-certificates git unzip xz-utils zip python3 \
    && rm -rf /var/lib/apt/lists/*

RUN curl -fsSL \
        "https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/flutter_linux_${FLUTTER_VERSION}-stable.tar.xz" \
        -o /tmp/flutter.tar.xz \
    && tar -xf /tmp/flutter.tar.xz -C /opt \
    && rm /tmp/flutter.tar.xz

ENV PATH="/opt/flutter/bin:/opt/flutter/bin/cache/dart-sdk/bin:${PATH}"

RUN git config --global --add safe.directory /opt/flutter \
    && flutter config --no-analytics \
    && flutter precache --web

WORKDIR /app
COPY pubspec.yaml pubspec.lock ./
RUN flutter pub get

COPY . .
# No service worker: an internal tool must always run the bundle that nginx
# just serves, never a copy cached by a previously installed worker. Flutter
# does not copy a worker from web/, so the stub below is written straight into
# the build output: it takes over, drops every cache and unregisters itself.
RUN flutter build web --release \
        --pwa-strategy=none \
        --dart-define=API_BASE_URL=/api \
        --dart-define=BUILD_ID=$(date -u +%Y%m%d-%H%M%S) \
    && printf '%s\n' \
        "self.addEventListener('install', () => self.skipWaiting());" \
        "self.addEventListener('fetch', () => {});" \
        "self.addEventListener('activate', (event) => {" \
        "  event.waitUntil(self.registration.unregister().then(() => self.caches.keys())" \
        "    .then((keys) => Promise.all(keys.map((key) => self.caches.delete(key)))));" \
        "});" \
        > /app/build/web/flutter_service_worker.js \
    && (git log --date=short --pretty=format:'%H%x09%ad%x09%s%x09%an%x09%P' -n 300 > /tmp/gitlog.tsv || true) \
    && printf '%s\n' \
      'import json' \
      'items=[]' \
      'path="/tmp/gitlog.tsv"' \
      'try:' \
      '    for line in open(path,encoding="utf-8"):' \
      '        line=line.rstrip("\n")' \
      '        if not line: continue' \
      "        parts=line.split('\\t',4)" \
      '        if len(parts)<4: continue' \
      '        commit,date,subject,author = parts[0],parts[1],parts[2],parts[3]' \
      "        parents = parts[4].strip().split() if len(parts) > 4 and parts[4].strip() else []" \
      "        items.append({'commit':commit,'date':date,'title':subject,'author':author,'parents':parents})" \
      'except Exception:' \
      '    pass' \
      "open('/app/build/web/build_history.json','w',encoding='utf-8').write(json.dumps(items,ensure_ascii=False))" \
      > /tmp/make_history.py \
    && python3 /tmp/make_history.py

FROM nginx:alpine
COPY --from=build /app/build/web /usr/share/nginx/html
COPY nginx.conf /etc/nginx/conf.d/default.conf
EXPOSE 80
