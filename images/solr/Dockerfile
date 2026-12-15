FROM solr:8.11.4

USER root

RUN apt-get update \
 && apt-get install -y --no-install-recommends curl \
 && rm -rf /var/lib/apt/lists/*

COPY --chown=solr:solr lib/ /opt/solr/amlhome/libs/
COPY --chown=solr:solr configsets/ /opt/solr/amlhome/configsets/
COPY --chown=solr:solr bin/ /opt/solr/amlhome/bin/

RUN chmod 0755 /opt/solr/amlhome/bin/*.sh

USER solr