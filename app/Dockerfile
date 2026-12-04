# syntax=docker/dockerfile:1

# The build stage always runs on the builder's native platform and Go
# cross-compiles for the target one: no QEMU emulation needed.
FROM --platform=$BUILDPLATFORM golang:1.27-alpine AS build
ARG TARGETOS
ARG TARGETARCH
ARG VERSION=dev

WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY . .
RUN CGO_ENABLED=0 GOOS=$TARGETOS GOARCH=$TARGETARCH \
    go build -trimpath -ldflags "-s -w -X main.version=${VERSION}" -o /out/demo-app .

# Static binary, no TLS client, no timezone handling: scratch is enough.
FROM scratch
COPY --from=build /out/demo-app /demo-app
EXPOSE 8080
# Numeric UID so that Kubernetes can enforce runAsNonRoot.
USER 65532:65532
ENTRYPOINT ["/demo-app"]
