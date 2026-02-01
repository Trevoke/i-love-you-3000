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

# Credentials are delivered via a named Docker volume (orchestrator-claude-credentials)
# mounted at /home/agent/.claude by PortRunner. The volume is seeded from host
# credentials by SandboxSupervisor on startup. No in-container sync needed.
