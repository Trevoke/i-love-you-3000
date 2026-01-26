# Orchestrator Agent Image
# Extends Claude Code sandbox with beads (Steve Yegge's agent memory system)
#
# Build:
#   docker build -t orchestrator-agent docker/orchestrator/
#
# Use:
#   docker sandbox run --template orchestrator-agent -w /path/to/project claude

FROM docker/sandbox-templates:claude-code

# Install beads CLI via go install
# Base image runs as 'agent' user, so Go installs to /home/agent/go/bin
RUN go install github.com/steveyegge/beads/cmd/bd@latest

# Add Go bin to PATH for the agent user
ENV PATH="${PATH}:/home/agent/go/bin"

# Verify installation
RUN bd --version || echo "beads installed (version check may not be supported)"

# =============================================================================
# Workaround for docker/for-mac#7827 - Credential persistence bug
# Docker sandbox stores credentials in container filesystem instead of
# persistent volume. When sandbox is recreated (needed for template switching),
# credentials are lost. We work around this by:
#   1. Mounting persistent volume at /claude-creds-backup (done by PortRunner)
#   2. This script syncs credentials between ~/.claude and the backup
#
# TODO: Remove this workaround when docker/for-mac#7827 is fixed
# =============================================================================
COPY --chown=agent:agent credential-sync.sh /usr/local/bin/credential-sync.sh
RUN chmod +x /usr/local/bin/credential-sync.sh \
    && echo '. /usr/local/bin/credential-sync.sh' >> /home/agent/.bashrc \
    && echo '. /usr/local/bin/credential-sync.sh' >> /home/agent/.profile
