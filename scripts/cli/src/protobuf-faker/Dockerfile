FROM node:16.3.0-alpine

RUN apk add --update nodejs npm bash

WORKDIR /app

# only for its protobufjs and mockjs modules: generate.js does not use mock-pb itself
RUN npm i mock-pb-cli@1.1.3 -g

COPY produce.sh generate.js ./protobuf-faker/
COPY proto ./protobuf-faker/proto
CMD ["bash", "/app/protobuf-faker/produce.sh"]
