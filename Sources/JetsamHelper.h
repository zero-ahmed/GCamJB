#ifndef JETSAM_HELPER_H
#define JETSAM_HELPER_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Attempts to raise the current process's Jetsam active/inactive memory limit
/// (in MB) using the private memorystatus_control syscall on jailbroken iOS.
/// Returns 0 on success, or negative errno on failure (e.g. unentitled/jailed).
int gcam_set_jetsam_limit_mb(int32_t limit_mb);

/// Returns the total physical RAM of the device in megabytes.
int32_t gcam_device_physical_ram_mb(void);

/// Returns current resident memory usage (RSS) of this process in megabytes.
int32_t gcam_current_rss_mb(void);

#ifdef __cplusplus
}
#endif

#endif /* JETSAM_HELPER_H */
