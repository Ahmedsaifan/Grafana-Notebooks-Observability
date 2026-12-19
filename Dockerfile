FROM golang:1.23-alpine AS build
WORKDIR /src
COPY demo-app/go.mod demo-app/go.mod
COPY demo-app/main.go demo-app/main.go
RUN cd demo-app && CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /demo-app .

FROM alpine:3.21
RUN addgroup -S app && adduser -S app -G app
COPY --from=build --chown=app:app /demo-app /demo-app
USER app
EXPOSE 8080
ENTRYPOINT ["/demo-app"]
