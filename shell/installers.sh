# shellcheck shell=bash
# shell/installers.sh — `wb tools install awsconfd`.
#
# Run by workbench-core in bash when the user asks (wb tools install|upgrade),
# never loaded into their shell. log_info/log_warn/log_error come from
# workbench's Core API.

# <module>/current/shell/installers.sh -> <module>/current/awsconfd, kept
# through "current" so the link follows every update.
_awsconfd_inst_bin="${BASH_SOURCE[0]%/*}"
_awsconfd_inst_bin="${_awsconfd_inst_bin%/*}/awsconfd"

# Puts awsconfd on PATH for scripts and cron: ~/.local/bin/awsconfd ->
# workbench's copy. Never replaces something that isn't our link.
install-awsconfd() {
    local target="${HOME}/.local/bin/awsconfd"
    if [[ ! -x "${_awsconfd_inst_bin}" ]]; then
        log_error "awsconfd: ${_awsconfd_inst_bin} is missing or not executable"
        return 1
    fi
    if [[ -L "${target}" ]]; then
        if [[ "$(readlink "${target}")" == "${_awsconfd_inst_bin}" ]]; then
            log_info "awsconfd: ${target} already links to workbench's copy"
            return 0
        fi
        log_warn "awsconfd: ${target} is a link to $(readlink "${target}"), not workbench's copy; left alone"
        log_warn "awsconfd: remove it and run 'wb tools install awsconfd' again to use workbench's copy"
        return 1
    fi
    if [[ -e "${target}" ]]; then
        log_warn "awsconfd: ${target} already exists (an install.sh copy?) and was left alone"
        log_warn "awsconfd: remove it and run 'wb tools install awsconfd' again to use workbench's copy"
        return 1
    fi
    mkdir -p "${HOME}/.local/bin" || return 1
    ln -s "${_awsconfd_inst_bin}" "${target}" || return 1
    log_info "awsconfd: linked ${target} -> ${_awsconfd_inst_bin}"
}

# 0 only for our own link. A standalone copy reports "not installed", so
# 'wb tools upgrade' never touches it.
installed-awsconfd() {
    [[ -L "${HOME}/.local/bin/awsconfd" ]] \
        && [[ "$(readlink "${HOME}/.local/bin/awsconfd")" == "${_awsconfd_inst_bin}" ]]
}
