FROM codeberg.org/forgejo/forgejo:17.0.2

# Install dependencies for Vault integration (needs root). Staying root at
# the end is deliberate: see the note above ENTRYPOINT.
# hadolint ignore=DL3002
USER root
RUN apk add --no-cache wget jq

# Copy init and bootstrap scripts (AppRole version)
COPY scripts/init-approle.sh /usr/local/bin/forgejo-init.sh
COPY scripts/forgejo-bootstrap.sh /usr/local/bin/forgejo-bootstrap.sh
RUN chmod +x /usr/local/bin/forgejo-init.sh /usr/local/bin/forgejo-bootstrap.sh

# Note: We don't set USER here - the original entrypoint handles user switching via s6-overlay
# This allows s6-overlay to properly initialize as root before dropping privileges

# Use init script as entrypoint (AppRole authentication). It hands over to
# the image's /usr/bin/entrypoint, which starts s6-svscan itself when it gets
# no arguments, so no CMD is set here: naming the supervisor's path pins it,
# and it moved from /bin to /usr/bin between Forgejo 1.21 and 17.
ENTRYPOINT ["/usr/local/bin/forgejo-init.sh"]
