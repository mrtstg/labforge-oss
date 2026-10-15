ARG GRAFANA_VERSION=12.2.0-17567790421-ubuntu
FROM grafana/grafana:${GRAFANA_VERSION}

ENV GF_PATHS_PLUGINS=/opt/grafana/plugins

USER root
RUN mkdir -p /opt/grafana/plugins \
    && chown -R grafana:0 /opt/grafana/plugins

USER grafana

RUN grafana cli \
    --pluginsDir /opt/grafana/plugins \
    plugins install yesoreyeram-infinity-datasource
