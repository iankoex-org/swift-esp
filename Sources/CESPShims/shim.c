// C targets must contain at least one source file to produce an archive.
#include "CESPShims.h"
#include "esp_attr.h"

const int cespidf_shim_present = 1;

// Single RTC-memory cell retained across deep sleep, used by ESPCore to
// expose a Swift sleep-entry timestamp (Swift statics live in DRAM and are
// lost when the RTC domain powers down in deep sleep).
static RTC_DATA_ATTR int64_t s_rtc_retained_value = 0;

void shim_rtc_retained_store(int64_t value) {
    s_rtc_retained_value = value;
}

int64_t shim_rtc_retained_load(void) {
    return s_rtc_retained_value;
}
