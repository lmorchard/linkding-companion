FROM docker:27-cli

RUN apk add --no-cache bash tzdata

WORKDIR /stack
COPY entrypoint.sh /usr/local/bin/entrypoint.sh
COPY run-pipeline.sh /usr/local/bin/run-pipeline.sh
RUN chmod +x /usr/local/bin/entrypoint.sh /usr/local/bin/run-pipeline.sh

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
CMD ["cron"]
