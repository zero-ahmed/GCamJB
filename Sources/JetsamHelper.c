#include "JetsamHelper.h"

#include <errno.h>
#include <mach/mach.h>
#include <sys/types.h>
#include <unistd.h>

#define MEMORYSTATUS_CMD_SET_JETSAM_TASK_LIMIT 6
#define MEMORYSTATUS_CMD_SET_JETSAM_HIGH_WATER_MARK 5

extern int memorystatus_control(uint32_t command, int32_t pid, uint32_t flags, void *buffer, size_t buffersize);

int gcam_set_jetsam_limit_mb(int32_t limit_mb) {
    if (limit_mb < 256) {
        return -EINVAL;
    }

    int32_t pid = getpid();
    // Try setting both hard task limit and high-water mark so burst RAW buffers
    // (4-16 frames * ~25-30MB) don't trigger Jetsam kills on 2-3GB jailbroken iPhones.
    int rc_task = memorystatus_control(MEMORYSTATUS_CMD_SET_JETSAM_TASK_LIMIT, pid, (uint32_t)limit_mb, NULL, 0);
    int rc_hwm = memorystatus_control(MEMORYSTATUS_CMD_SET_JETSAM_HIGH_WATER_MARK, pid, (uint32_t)limit_mb, NULL, 0);

    if (rc_task == 0 || rc_hwm == 0) {
        return 0;
    }
    return -errno;
}

int32_t gcam_device_physical_ram_mb(void) {
    uint64_t mem_bytes = 0;
    int mib[2];
    extern int sysctlbyname(const char *name, void *oldp, size_t *oldlenp, void *newp, size_t newlen);
    size_t len = sizeof(mem_bytes);
    (void)mib;
    if (sysctlbyname("hw.memsize", &mem_bytes, &len, NULL, 0) == 0) {
        return (int32_t)(mem_bytes / (1024ULL * 1024ULL));
    }
    return 2048;
}

int32_t gcam_current_rss_mb(void) {
    struct mach_task_basic_info info;
    mach_msg_type_number_t count = MACH_TASK_BASIC_INFO_COUNT;
    if (task_info(mach_task_self(), MACH_TASK_BASIC_INFO, (task_info_t)&info, &count) == KERN_SUCCESS) {
        return (int32_t)(info.resident_size / (1024ULL * 1024ULL));
    }
    return -1;
}
