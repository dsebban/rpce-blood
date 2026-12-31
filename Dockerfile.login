# syntax=docker/dockerfile:1

# One-time Gemini sign-in for surf, over a password-protected remote screen. Not for running rpce-blood.
#   docker build -f Dockerfile.login -t rpce-blood-login .
#   docker run --rm -it -p 127.0.0.1:5900:5900 -v rpce-state:/state rpce-blood-login
ARG IMAGE=ghcr.io/dsebban/rpce-blood:latest
FROM ${IMAGE}
USER root
RUN apt-get update \
    && apt-get install -y --no-install-recommends xvfb x11vnc openbox \
    && rm -rf /var/lib/apt/lists/*
COPY --chmod=0755 tools/docker/surf-login.sh /usr/local/bin/surf-login
USER rpce:rpce
EXPOSE 5900
ENTRYPOINT ["/usr/local/bin/surf-login"]
CMD []
