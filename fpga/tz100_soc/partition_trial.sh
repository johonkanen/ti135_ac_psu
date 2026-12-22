#!/bin/bash
# A trial of Efinity partitions (2026-12-19), not part of build.sh.
# partition_trial.sh <variant> <pdefn file or - for none> [flow]; STUB=1 builds u_platform from its ports alone.
#   ./partition_trial.sh pex soc_export.pdefn           the SoC placed and routed in its box -> outflow_pex/tz100_soc_pex.SoC.part
#   STUB=1 ./partition_trial.sh pst soc_import.pdefn    the image with that SoC imported as it was routed
# the application image's project under the name tz100_soc_<variant>,
# with a partition definition file, built into outflow_<variant>/
set -e
cd "$(dirname "$0")"
export PATH="$HOME/.local/opt/temurin17-jre/bin:$PATH"; unset NO_PROXY no_proxy
source ~/efinity/2026.2/bin/setup.sh > /dev/null
export FPGA_DEVICE=$(cat device.txt)
v=$1; pdefn=$2; flow=${3:-compile}
if [ -n "$STUB" ]; then   # the module's port list and nothing else
    mkdir -p generated
    python3 - <<'PY'
import re
h = re.search(r'^module tz100_soc_platform\b.*?\);', open('tz100_soc_platform.v').read(), re.S | re.M).group(0)
open('generated/tz100_soc_platform_stub.v', 'w').write(h + '\nendmodule\n')
PY
fi
python3 make_project.py application > /dev/null
sed -e "s/tz100_soc_application/tz100_soc_$v/g" -e "s/work_\([a-z]*\)_application/work_\1_$v/" \
    -e "s|<efx:top_vhdl_arch name=\"\" />|&\n        <efx:partition_definitions name=\"$pdefn\" />|" \
    tz100_soc_application.xml > tz100_soc_$v.xml
[ "$pdefn" = - ] && sed -i '/partition_definitions/d' tz100_soc_$v.xml
[ -n "$STUB" ] && sed -i 's|name="tz100_soc_platform.v"|name="generated/tz100_soc_platform_stub.v"|' tz100_soc_$v.xml
sed -e "s/name=\"tz100_soc\"/name=\"tz100_soc_$v\"/" tz100_soc.peri.xml > tz100_soc_$v.peri.xml
grep -n "partition\|work_dir\|peri_file\|project name" tz100_soc_$v.xml | cut -c1-120
rm -f outflow_$v/tz100_soc_$v.err.log
start=$(date +%s)
efx_run --prj tz100_soc_$v.xml --output_dir outflow_$v -f $flow
echo "flow $flow of $v: $(( $(date +%s) - start )) s"
