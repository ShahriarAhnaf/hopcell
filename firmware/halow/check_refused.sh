#!/bin/bash
# Each of these must fail to build, and for the right reason. Run after a normal build.
. "$IDF_PATH/export.sh" > /dev/null
bad=0
try() {
  cp build/config/sdkconfig.h saved.h
  sed -i "s|^#define $1 .*|#define $1 $2|" build/config/sdkconfig.h
  cmp -s saved.h build/config/sdkconfig.h && { echo "FAIL  $1 was not found"; bad=1; }
  out=$(ninja -C build esp-idf/main/CMakeFiles/__idf_main.dir/main.cpp.obj 2>&1)
  if [ $? -ne 0 ] && grep -q "NOT CERTIFIED IN CANADA: this $3" <<< "$out"; then echo "ok    refused $1 = $2"
  else echo "FAIL  not refused: $1 = $2"; tail -5 <<< "$out"; bad=1; fi
  mv saved.h build/config/sdkconfig.h
}
try CONFIG_MM_BCF_FILE '"bcf_mf08651_us.bin"' 'HaLow module'
try CONFIG_MM_BCF_FILE '"bcf_aw_hm593.bin"' 'HaLow module'
try CONFIG_IDF_TARGET '"esp32c6"' 'processor'
try CONFIG_HOPCELL_CHANNEL 51 'channel'
try CONFIG_HOPCELL_CHANNEL 28 'channel'
ninja -C build esp-idf/main/CMakeFiles/__idf_main.dir/main.cpp.obj > /dev/null || { echo "FAIL  the normal build no longer works"; bad=1; }
exit $bad
