#!/bin/bash

# Migration Planner UI + API Local Development Runner
# This script automates the complete local development setup for both API and UI

set -e
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
PURPLE='\033[0;35m'
NC='\033[0m'
API_REPO_URL="${MIGRATION_PLANNER_API_REPO_URL:-https://github.com/testetson22/migration-planner.git}"
API_REPO_BRANCH="${MIGRATION_PLANNER_API_REPO_BRANCH:-add-run-locally-script}"
API_DIR="${MIGRATION_PLANNER_API_DIR:-../migration-planner}"
API_SCRIPT_NAME="scripts/run_locally.sh"
UI_PORT=3000
API_PORT=3443

print_status() {
    echo -e "${BLUE}[INFO]${NC} $1"
}

print_success() {
    echo -e "${GREEN}[SUCCESS]${NC} $1"
}

print_warning() {
    echo -e "${YELLOW}[WARNING]${NC} $1"
}

print_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

command_exists() {
    command -v "$1" >/dev/null 2>&1
}

check_port() {
    local port="$1"
    if command -v lsof >/dev/null 2>&1; then
        if lsof -i ":$port" >/dev/null 2>&1; then
            return 0
        fi
    elif command -v netstat >/dev/null 2>&1; then
        if netstat -an | grep -q ":$port "; then
            return 0
        fi
    fi
    return 1
}
check_prerequisites() {
    print_status "Checking Prerequisites"
    
    local missing_deps=()
    if ! command_exists go; then
        missing_deps+=("Go 1.19 or later (for API)")
    fi
    
    if ! command_exists make; then
        missing_deps+=("Make (for API)")
    fi
    
    if ! command_exists git; then
        missing_deps+=("Git")
    fi
    if ! command_exists node; then
        missing_deps+=("Node.js 18 or later (for UI)")
    else
        local node_version=$(node --version | cut -d'v' -f2 | cut -d'.' -f1)
        if [ "$node_version" -lt 18 ]; then
            missing_deps+=("Node.js 18 or later (current: $(node --version))")
        fi
    fi
    
    if ! command_exists npm; then
        missing_deps+=("npm 8 or later (for UI)")
    else
        local npm_version=$(npm --version | cut -d'.' -f1)
        if [ "$npm_version" -lt 8 ]; then
            missing_deps+=("npm 8 or later (current: $(npm --version))")
        fi
    fi
    local has_container_runtime=false
    if command_exists podman; then
        has_container_runtime=true
    elif command_exists docker; then
        has_container_runtime=true
    fi
    
    if [ "$has_container_runtime" = false ]; then
        missing_deps+=("Docker or Podman (for API database)")
    fi
    
    if [ ${#missing_deps[@]} -ne 0 ]; then
        print_error "Missing required dependencies:"
        for dep in "${missing_deps[@]}"; do
            echo "  - $dep"
        done
        echo ""
        echo "Please install the missing dependencies and run this script again."
        exit 1
    fi
    
    print_success "All prerequisites are installed"
}
setup_api() {
    print_status "Setting Up Migration Planner API"
    if [ ! -d "$API_DIR" ]; then
        if [ -n "$MIGRATION_PLANNER_API_REPO_URL" ] || [ -z "$MIGRATION_PLANNER_API_DIR" ]; then
            print_status "Creating directory structure for API repository"
            mkdir -p "$(dirname "$API_DIR")"
            print_status "Cloning Migration Planner API repository to: $API_DIR"
            print_status "Repository: $API_REPO_URL"
            print_status "Branch: $API_REPO_BRANCH"
            git clone -b "$API_REPO_BRANCH" "$API_REPO_URL" "$API_DIR"
            print_success "API repository cloned successfully"
        else
            print_error "Migration Planner API directory not found: $API_DIR"
            print_error "Either:"
            print_error "  1. Set MIGRATION_PLANNER_API_DIR to point to an existing repository"
            print_error "  2. Let the script clone the repository automatically"
            print_error "  3. Set MIGRATION_PLANNER_API_REPO_URL to clone from a custom repository"
            exit 1
        fi
    else
        print_status "Using existing API repository at: $API_DIR"
    fi
    
    local api_script_path="$API_DIR/$API_SCRIPT_NAME"
    if [ ! -f "$api_script_path" ]; then
        print_error "API setup script not found: $api_script_path"
        print_error "Please ensure you have the migration-planner repository with the setup script."
        exit 1
    fi
    
    print_status "Found API repository at: $API_DIR"
    print_status "Using API setup script: $api_script_path"
    chmod +x "$api_script_path"
    
    print_status "Running API setup (this may take a few minutes)..."
    cd "$API_DIR"
    if "./$API_SCRIPT_NAME" --no-run; then
        print_success "API setup completed successfully"
    else
        print_error "API setup failed. Please check the output above."
        exit 1
    fi
    
    cd - > /dev/null
}
setup_ui() {
    print_status "Setting Up Migration Planner UI"
    if [ ! -f "package.json" ]; then
        print_error "package.json not found. Please run this script from the UI project root directory."
        exit 1
    fi
    
    print_status "Installing UI dependencies..."
    if npm install; then
        print_success "UI dependencies installed successfully"
    else
        print_error "Failed to install UI dependencies"
        exit 1
    fi
    
    print_status "Running UI validation checks..."
    if npm run lint:js; then
        print_success "Linting passed"
    else
        print_warning "Linting failed, but continuing..."
    fi
    
    if npm run type-check; then
        print_success "Type checking passed"
    else
        print_warning "Type checking failed, but continuing..."
    fi
}

start_api() {
    print_status "Starting Migration Planner API"
    
    if check_port $API_PORT; then
        print_warning "Port $API_PORT is already in use. API might already be running."
        return 0
    fi
    
    if [ ! -d "$API_DIR" ]; then
        print_error "Migration Planner API directory not found. Please run setup first."
        return 1
    fi
    
    cd "$API_DIR"
    
    print_status "Starting API server in background..."
    
    export MIGRATION_PLANNER_AGENT_AUTH_ENABLED=false
    export MIGRATION_PLANNER_AUTH=none

    nohup make run > ../api.log 2>&1 &
    local api_pid=$!
    echo $api_pid > ../api.pid
    
    cd - > /dev/null
    
    print_status "Waiting for API to be ready..."
    local max_attempts=30
    local attempt=0
    
    while [ $attempt -lt $max_attempts ]; do
        if check_port $API_PORT; then
            print_success "API is running on port $API_PORT"
            return 0
        fi
        sleep 2
        attempt=$((attempt + 1))
        echo -n "."
    done
    
    echo ""
    print_error "API failed to start within expected time. Check ../api.log for details."
    return 1
}

start_ui() {
    print_status "Starting Migration Planner UI"
    
    if check_port $UI_PORT; then
        print_warning "Port $UI_PORT is already in use. Do you want to continue anyway? (y/N): "
        read -r response
        if [[ ! "$response" =~ ^[Yy]$ ]]; then
            print_status "Exiting..."
            exit 0
        fi
    fi
    
    print_status "Setting up UI environment for local development..."
    
    export PLANNER_LOCAL_DEV=true
    
    print_success "Setup completed successfully!"
    echo ""
    print_warning "Starting Migration Planner UI in development mode..."
    print_warning "UI will be available at: http://localhost:$UI_PORT"
    print_warning "API is available at: http://localhost:$API_PORT"
    echo ""
    print_status "You can test the API with: curl http://localhost:$API_PORT/api/v1/sources"
    print_status "Press Ctrl+C to stop both API and UI servers"
    echo ""
    
    trap cleanup_on_exit INT TERM

    npm run start:standalone
}

cleanup_on_exit() {
    echo ""
    print_status "Shutting down servers..."
    
    if [ -f "../api.pid" ]; then
        local api_pid=$(cat ../api.pid)
        if kill -0 $api_pid 2>/dev/null; then
            print_status "Stopping API server (PID: $api_pid)..."
            kill $api_pid 2>/dev/null || true
            sleep 2
            kill -9 $api_pid 2>/dev/null || true
        fi
        rm -f ../api.pid
    fi
    
    if command_exists lsof; then
        local api_pids=$(lsof -ti:$API_PORT 2>/dev/null || true)
        local ui_pids=$(lsof -ti:$UI_PORT 2>/dev/null || true)
        
        if [ -n "$api_pids" ]; then
            print_status "Cleaning up remaining API processes..."
            echo $api_pids | xargs kill -9 2>/dev/null || true
        fi
        
        if [ -n "$ui_pids" ]; then
            print_status "Cleaning up remaining UI processes..."
            echo $ui_pids | xargs kill -9 2>/dev/null || true
        fi
    fi
    
    echo ""
    print_success "Cleanup completed. Goodbye!"
    exit 0
}

show_troubleshooting() {
    echo ""
    echo "Troubleshooting:"
    echo "==============="
    echo ""
    echo "API Issues:"
    echo "  - Check API logs: tail -f ../api.log"
    echo "  - Verify API is running: curl http://localhost:$API_PORT/api/v1/info"
    echo "  - Manual API setup: cd $API_DIR && make run"
    echo ""
    echo "UI Issues:"
    echo "  - Check if Node.js version >= 18: node --version"
    echo "  - Check if npm version >= 8: npm --version"
    echo "  - Clear npm cache: npm cache clean --force"
    echo "  - Reinstall dependencies: rm -rf node_modules && npm install"
    echo ""
    echo "Container Runtime Issues (for API database):"
    echo "  - For Podman: podman machine init && podman machine start"
    echo "  - For Docker: Start Docker Desktop"
    echo ""
    echo "Port Conflicts:"
    echo "  - Check what's using port $UI_PORT: lsof -i :$UI_PORT"
    echo "  - Check what's using port $API_PORT: lsof -i :$API_PORT"
    echo ""
    echo "Environment Variables:"
    echo "  - PLANNER_LOCAL_DEV=true (for UI local development mode)"
    echo "  - MIGRATION_PLANNER_AUTH=none (for API)"
    echo "  - MIGRATION_PLANNER_AGENT_AUTH_ENABLED=false (for API)"
    echo "  - MIGRATION_PLANNER_API_DIR=path (custom API directory, default: ../migration-planner)"
    echo "  - MIGRATION_PLANNER_API_REPO_URL=url (custom API repository URL)"
    echo "  - MIGRATION_PLANNER_API_REPO_BRANCH=branch (custom API repository branch)"
    echo ""
}

show_usage() {
    echo "Usage: $0 [OPTIONS]"
    echo ""
    echo "This script automates the complete local development setup for Migration Planner:"
    echo "  1. Check prerequisites (Node.js, Go, Git, container runtime, etc.)"
    echo "  2. Clone Migration Planner API repository (if not exists)"
    echo "  3. Execute API setup script from repository"
    echo "  4. Setup and configure the API (database, OPA policies, etc.)"
    echo "  5. Install UI dependencies and run validation"
    echo "  6. Start API server in background"
    echo "  7. Start UI development server"
    echo "  8. Provide cleanup on exit"
    echo ""
    echo "Options:"
    echo "  -h, --help          Show this help message"
    echo "  --api-only          Only setup and start the API"
    echo "  --ui-only           Only setup and start the UI (assumes API is running)"
    echo "  --setup-only        Setup everything but don't start servers"
    echo "  --skip-api-setup    Skip API setup (assumes it's already configured)"
    echo "  --skip-ui-setup     Skip UI setup (assumes dependencies are installed)"
    echo ""
    echo "Examples:"
    echo "  $0                  # Complete setup and run both API and UI"
    echo "  $0 --api-only       # Only setup and run API"
    echo "  $0 --ui-only        # Only run UI (API must be running separately)"
    echo "  $0 --setup-only     # Setup everything but don't start servers"
    echo ""
    echo "  # Use existing local API repository"
    echo "  MIGRATION_PLANNER_API_DIR=/path/to/existing/api $0"
    echo ""
    echo "  # Clone from custom repository"
    echo "  MIGRATION_PLANNER_API_REPO_URL=https://github.com/user/fork.git $0"
    echo ""
    echo "  # Use custom branch"
    echo "  MIGRATION_PLANNER_API_REPO_BRANCH=my-feature-branch $0"
    echo ""
    echo "Development URLs (when running):"
    echo "  - UI: http://localhost:$UI_PORT"
    echo "  - API: http://localhost:$API_PORT"
    echo ""
    echo "API Endpoints:"
    echo "  - Sources: curl http://localhost:$API_PORT/api/v1/sources"
    echo "  - Info: curl http://localhost:$API_PORT/api/v1/info"
    echo "  - Assessments: curl http://localhost:$API_PORT/api/v1/assessments"
    echo ""
    show_troubleshooting
}

main() {
    local api_only=false
    local ui_only=false
    local setup_only=false
    local skip_api_setup=false
    local skip_ui_setup=false
    
    while [[ $# -gt 0 ]]; do
        case $1 in
            -h|--help)
                show_usage
                exit 0
                ;;
            --api-only)
                api_only=true
                shift
                ;;
            --ui-only)
                ui_only=true
                shift
                ;;
            --setup-only)
                setup_only=true
                shift
                ;;
            --skip-api-setup)
                skip_api_setup=true
                shift
                ;;
            --skip-ui-setup)
                skip_ui_setup=true
                shift
                ;;
            *)
                print_error "Unknown option: $1"
                show_usage
                exit 1
                ;;
        esac
    done
    
    echo "=============================================="
    echo "Migration Planner UI + API Development Setup"
    echo "=============================================="
    echo ""
    
    if [ "$api_only" = true ] && [ "$ui_only" = true ]; then
        print_error "Cannot use --api-only and --ui-only together"
        exit 1
    fi
    
    check_prerequisites
    
    if [ "$ui_only" = false ] && [ "$skip_api_setup" = false ]; then
        setup_api
    fi
    
    if [ "$api_only" = false ] && [ "$skip_ui_setup" = false ]; then
        setup_ui
    fi
    
    if [ "$setup_only" = true ]; then
        print_success "Setup completed. Servers not started as requested."
        print_status "To start API: cd $API_DIR && make run"
        print_status "To start UI: PLANNER_LOCAL_DEV=true npm run start:standalone"
        exit 0
    fi
    
    if [ "$ui_only" = false ]; then
        if ! start_api; then
            print_error "Failed to start API. Check the logs and try again."
            exit 1
        fi
    fi
    
    if [ "$api_only" = false ]; then
        start_ui
    else
        print_success "API is running on http://localhost:$API_PORT"
        print_status "Press Ctrl+C to stop the API server"
        
        trap cleanup_on_exit INT TERM
        while true; do
            sleep 1
        done
    fi
}

main "$@"
