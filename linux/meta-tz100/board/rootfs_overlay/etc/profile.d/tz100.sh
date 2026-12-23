# the system's commands (ip, fw_printenv, ...) for the maintenance login too, which has sudo for them
case ":$PATH:" in *:/usr/sbin:*) ;; *) PATH="$PATH:/usr/sbin:/sbin"; export PATH ;; esac
