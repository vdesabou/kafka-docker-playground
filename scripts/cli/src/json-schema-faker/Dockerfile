FROM node:14

WORKDIR /app

COPY package*.json ./
RUN npm install

# playground topic produce mounts generate.js and ../avro-faker/field-names.js from the repository: copy field-names.js
# here before a build (see notes.txt)
COPY generate.js field-names.js ./

CMD ["node", "generate.js"]
