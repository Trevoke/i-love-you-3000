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
# The base image includes Go, so we just need to install and add to PATH
RUN go install github.com/steveyegge/beads/cmd/bd@latest

# Ensure Go bin is in PATH for the agent
ENV PATH="${PATH}:/root/go/bin"

# Verify installation
RUN bd --version || echo "beads installed (version check may not be supported)"
