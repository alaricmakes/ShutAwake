#include "HardwareBridge.h"

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/ps/IOPowerSources.h>
#include <IOKit/ps/IOPSKeys.h>
#include <mach/mach.h>
#include <mach/mach_host.h>
#include <sys/sysctl.h>
#include <libproc.h>
#include <sys/proc_info.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>

// MARK: - Private IOHID Declarations (Read-only Apple Silicon temperature sensors)

typedef struct __IOHIDEventSystemClient *IOHIDEventSystemClientRef;
typedef struct __IOHIDServiceClient *IOHIDServiceClientRef;
typedef struct __IOHIDEvent *IOHIDEventRef;

extern IOHIDEventSystemClientRef IOHIDEventSystemClientCreate(CFAllocatorRef allocator);
extern int IOHIDEventSystemClientSetMatching(IOHIDEventSystemClientRef client, CFDictionaryRef match);
extern CFArrayRef IOHIDEventSystemClientCopyServices(IOHIDEventSystemClientRef client);
extern CFTypeRef IOHIDServiceClientCopyProperty(IOHIDServiceClientRef service, CFStringRef key);
extern IOHIDEventRef IOHIDServiceClientCopyEvent(IOHIDServiceClientRef service, int64_t type, int32_t options, int64_t timestamp);
extern double IOHIDEventGetFloatValue(IOHIDEventRef event, int32_t field);

// MARK: - AppleSMC 80-byte ABI Structs

typedef struct {
    char major;
    char minor;
    char build;
    char reserved[1];
    uint16_t release;
} SMCKeyData_vers_t;

typedef struct {
    uint16_t version;
    uint16_t length;
    uint32_t cpuPLimit;
    uint32_t gpuPLimit;
    uint32_t memPLimit;
} SMCKeyData_pLimitData_t;

typedef struct {
    uint32_t dataSize;
    uint32_t dataType;
    char dataAttributes;
} SMCKeyData_keyInfo_t;

typedef struct {
    uint32_t key;
    SMCKeyData_vers_t vers;
    SMCKeyData_pLimitData_t pLimitData;
    SMCKeyData_keyInfo_t keyInfo;
    char result;
    char status;
    char data8;
    uint32_t data32;
    uint8_t bytes[32];
} SMCKeyData_t;

static uint32_t smc_to_4cc(const char *s) {
    return ((uint32_t)(uint8_t)s[0] << 24)
         | ((uint32_t)(uint8_t)s[1] << 16)
         | ((uint32_t)(uint8_t)s[2] << 8)
         | (uint32_t)(uint8_t)s[3];
}

static void smc_from_4cc(uint32_t v, char out[5]) {
    out[0] = (char)((v >> 24) & 0xff);
    out[1] = (char)((v >> 16) & 0xff);
    out[2] = (char)((v >> 8) & 0xff);
    out[3] = (char)(v & 0xff);
    out[4] = '\0';
}

static bool smc_read_double(io_connect_t conn, const char *key, double *outDouble) {
    SMCKeyData_t inp;
    SMCKeyData_t out;
    memset(&inp, 0, sizeof(inp));
    memset(&out, 0, sizeof(out));
    size_t outSize = sizeof(SMCKeyData_t);

    inp.key = smc_to_4cc(key);
    inp.data8 = 9; // kSMCGetKeyInfo
    kern_return_t kr = IOConnectCallStructMethod(conn, 2, &inp, sizeof(inp), &out, &outSize);
    if (kr != KERN_SUCCESS || out.result != 0) {
        return false;
    }

    SMCKeyData_keyInfo_t info = out.keyInfo;
    memset(&inp, 0, sizeof(inp));
    memset(&out, 0, sizeof(out));
    outSize = sizeof(SMCKeyData_t);

    inp.key = smc_to_4cc(key);
    inp.keyInfo.dataSize = info.dataSize;
    inp.data8 = 5; // kSMCReadKey
    kr = IOConnectCallStructMethod(conn, 2, &inp, sizeof(inp), &out, &outSize);
    if (kr != KERN_SUCCESS || out.result != 0) {
        return false;
    }

    char typeStr[5];
    smc_from_4cc(info.dataType, typeStr);

    if (strcmp(typeStr, "flt ") == 0 && info.dataSize == 4) {
        float f = 0.0f;
        memcpy(&f, out.bytes, 4);
        if (!isfinite(f)) return false;
        *outDouble = (double)f;
        return true;
    } else if (strcmp(typeStr, "fpe2") == 0 && info.dataSize == 2) {
        *outDouble = (double)((out.bytes[0] << 6) | (out.bytes[1] >> 2));
        return true;
    } else if (strcmp(typeStr, "sp78") == 0 && info.dataSize == 2) {
        int16_t raw = (int16_t)(((uint16_t)out.bytes[0] << 8) | out.bytes[1]);
        *outDouble = (double)raw / 256.0;
        return true;
    } else if (strcmp(typeStr, "ui8 ") == 0 && info.dataSize == 1) {
        *outDouble = (double)out.bytes[0];
        return true;
    } else if (strcmp(typeStr, "ui16") == 0 && info.dataSize == 2) {
        uint16_t u = (uint16_t)(((uint16_t)out.bytes[0] << 8) | out.bytes[1]);
        *outDouble = (double)u;
        return true;
    } else if (strcmp(typeStr, "ui32") == 0 && info.dataSize == 4) {
        uint32_t u = ((uint32_t)out.bytes[0] << 24)
                   | ((uint32_t)out.bytes[1] << 16)
                   | ((uint32_t)out.bytes[2] << 8)
                   | (uint32_t)out.bytes[3];
        *outDouble = (double)u;
        return true;
    }
    return false;
}

// MARK: - 1. CPU Temperature via IOHID

// Reports the hottest sensor: an average hides a single hot spot.
static bool read_cpu_temperature(double *outMaxTemp) {
    IOHIDEventSystemClientRef client = IOHIDEventSystemClientCreate(kCFAllocatorDefault);
    if (!client) return false;

    int pageVal = 0xff00;
    int usageVal = 5;
    CFNumberRef pageNum = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &pageVal);
    CFNumberRef usageNum = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &usageVal);
    const void *keys[2] = { CFSTR("PrimaryUsagePage"), CFSTR("PrimaryUsage") };
    const void *vals[2] = { pageNum, usageNum };
    CFDictionaryRef match = CFDictionaryCreate(
        kCFAllocatorDefault, keys, vals, 2,
        &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks
    );

    IOHIDEventSystemClientSetMatching(client, match);
    CFRelease(match);
    CFRelease(pageNum);
    CFRelease(usageNum);

    CFArrayRef services = IOHIDEventSystemClientCopyServices(client);
    if (!services) {
        CFRelease(client);
        return false;
    }

    double primaryMax = 0.0;
    double fallbackMax = 0.0;

    const int64_t kIOHIDEventTypeTemperature = 15;
    const int32_t kTempField = 15 << 16;

    CFIndex count = CFArrayGetCount(services);
    for (CFIndex i = 0; i < count; i++) {
        IOHIDServiceClientRef svc = (IOHIDServiceClientRef)CFArrayGetValueAtIndex(services, i);
        if (!svc) continue;

        CFTypeRef prodRef = IOHIDServiceClientCopyProperty(svc, CFSTR("Product"));
        char nameBuf[128] = {0};
        if (prodRef) {
            if (CFGetTypeID(prodRef) == CFStringGetTypeID()) {
                CFStringGetCString((CFStringRef)prodRef, nameBuf, sizeof(nameBuf), kCFStringEncodingUTF8);
            }
            CFRelease(prodRef);
        }

        // Skip battery and SSD sensors
        if (strstr(nameBuf, "battery") || strstr(nameBuf, "Battery") || strstr(nameBuf, "NAND")) {
            continue;
        }

        IOHIDEventRef event = IOHIDServiceClientCopyEvent(svc, kIOHIDEventTypeTemperature, 0, 0);
        if (!event) continue;

        double temp = IOHIDEventGetFloatValue(event, kTempField);
        CFRelease(event);

        if (temp < 15.0 || temp > 115.0 || !isfinite(temp)) continue;

        // Primary: Apple Silicon CPU/SoC die temperature sensors
        if (strstr(nameBuf, "tdie") != NULL
            || strstr(nameBuf, "pACC MTR") != NULL
            || strstr(nameBuf, "eACC MTR") != NULL
            || strstr(nameBuf, "SOC MTR") != NULL) {
            if (temp > primaryMax) primaryMax = temp;
        } else if (strstr(nameBuf, "tcal") == NULL) {
            if (temp > fallbackMax) fallbackMax = temp;
        }
    }

    CFRelease(services);
    CFRelease(client);

    // Accepted readings are all >= 15, so 0 means "none found".
    if (primaryMax > 0.0) {
        *outMaxTemp = primaryMax;
        return true;
    }
    if (fallbackMax > 0.0) {
        *outMaxTemp = fallbackMax;
        return true;
    }
    return false;
}

// MARK: - 2. Fan & System Power via AppleSMC + IOPowerSources

static bool dict_int(CFDictionaryRef dict, CFStringRef key, int *out) {
    CFTypeRef value = CFDictionaryGetValue(dict, key);
    return value && CFGetTypeID(value) == CFNumberGetTypeID()
        && CFNumberGetValue((CFNumberRef)value, kCFNumberIntType, out);
}

static void read_power_source(HardwareSnapshot *snap) {
    CFTypeRef info = IOPSCopyPowerSourcesInfo();
    if (!info) return;

    CFStringRef type = IOPSGetProvidingPowerSourceType(info);
    if (type && CFStringCompare(type, CFSTR(kIOPSACPowerValue), 0) == kCFCompareEqualTo) {
        snap->isOnACPower = true;
    }

    CFArrayRef list = IOPSCopyPowerSourcesList(info);
    if (list) {
        CFIndex count = CFArrayGetCount(list);
        for (CFIndex i = 0; i < count; i++) {
            CFDictionaryRef desc = IOPSGetPowerSourceDescription(info, CFArrayGetValueAtIndex(list, i));
            if (!desc) continue;
            // Skip UPS devices: only the built-in battery matters here.
            CFTypeRef kind = CFDictionaryGetValue(desc, CFSTR(kIOPSTypeKey));
            if (!kind || !CFEqual(kind, CFSTR(kIOPSInternalBatteryType))) continue;
            int current = 0, maximum = 0;
            if (dict_int(desc, CFSTR(kIOPSCurrentCapacityKey), &current)
                && dict_int(desc, CFSTR(kIOPSMaxCapacityKey), &maximum) && maximum > 0) {
                snap->batteryValid = true;
                snap->batteryPercent = (double)current * 100.0 / (double)maximum;
                break;
            }
        }
        CFRelease(list);
    }
    CFRelease(info);
}

static void read_smc_fan_and_power(HardwareSnapshot *snap) {
    read_power_source(snap);

    io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!svc) return;

    io_connect_t conn = 0;
    kern_return_t kr = IOServiceOpen(svc, mach_task_self(), 0, &conn);
    IOObjectRelease(svc);
    if (kr != KERN_SUCCESS) return;

    // Fan count & RPM
    double fnum = 0.0;
    if (smc_read_double(conn, "FNum", &fnum) && fnum >= 1.0) {
        int32_t n = (int32_t)fnum;
        if (n > 4) n = 4;
        snap->fanCount = n;

        double maxActualRPM = 0.0;
        double maxLimitRPM = 0.0;
        double maxPct = 0.0;

        for (int32_t i = 0; i < n; i++) {
            char keyAc[5] = { 'F', (char)('0' + i), 'A', 'c', '\0' };
            char keyMx[5] = { 'F', (char)('0' + i), 'M', 'x', '\0' };
            double ac = 0.0, mx = 0.0;
            bool hasAc = smc_read_double(conn, keyAc, &ac);
            bool hasMx = smc_read_double(conn, keyMx, &mx);
            if (hasAc) {
                if (ac < 0.0) ac = 0.0;
                if (ac > maxActualRPM) maxActualRPM = ac;
                if (hasMx && mx > 0.0) {
                    if (mx > maxLimitRPM) maxLimitRPM = mx;
                    double pct = (ac / mx) * 100.0;
                    if (pct > 100.0) pct = 100.0;
                    if (pct < 0.0) pct = 0.0;
                    if (pct > maxPct) maxPct = pct;
                }
            }
        }

        snap->fanRPM = maxActualRPM;
        snap->fanMaxRPM = maxLimitRPM;
        snap->fanStopped = (maxActualRPM < 10.0);
        snap->fanPercent = snap->fanStopped ? 0.0 : maxPct;
    }

    // System Total Power (Watts): PSTR is Apple Silicon System Total Power, PDTR fallback
    double watts = 0.0;
    if (smc_read_double(conn, "PSTR", &watts) && watts >= 0.0 && watts < 300.0) {
        snap->powerValid = true;
        snap->systemWatts = watts;
    } else if (smc_read_double(conn, "PDTR", &watts) && watts >= 0.0 && watts < 300.0) {
        snap->powerValid = true;
        snap->systemWatts = watts;
    }

    IOServiceClose(conn);
}

// MARK: - 3. Memory Usage (Activity Monitor "Memory Used" formula)

static void read_memory_usage(HardwareSnapshot *snap) {
    uint64_t totalBytes = 0;
    size_t len = sizeof(totalBytes);
    if (sysctlbyname("hw.memsize", &totalBytes, &len, NULL, 0) != 0 || totalBytes == 0) {
        return;
    }

    vm_size_t pageSize = 0;
    if (host_page_size(mach_host_self(), &pageSize) != KERN_SUCCESS || pageSize == 0) {
        return;
    }

    vm_statistics64_data_t vm;
    mach_msg_type_number_t count = HOST_VM_INFO64_COUNT;
    if (host_statistics64(mach_host_self(), HOST_VM_INFO64, (host_info64_t)&vm, &count) != KERN_SUCCESS) {
        return;
    }

    // Activity Monitor Memory Used = App Memory (internal - purgeable) + Wired + Compressed
    uint64_t appPages = (vm.internal_page_count > vm.purgeable_count)
        ? (vm.internal_page_count - vm.purgeable_count)
        : 0;
    uint64_t usedPages = appPages + (uint64_t)vm.wire_count + (uint64_t)vm.compressor_page_count;
    uint64_t usedBytes = usedPages * (uint64_t)pageSize;
    if (usedBytes > totalBytes) usedBytes = totalBytes;

    const double gib = 1024.0 * 1024.0 * 1024.0;
    snap->memoryValid = true;
    snap->memoryUsedGB = (double)usedBytes / gib;
    snap->memoryTotalGB = (double)totalBytes / gib;
    snap->memoryPercent = ((double)usedBytes / (double)totalBytes) * 100.0;
}

// MARK: - Public Entry Point

HardwareSnapshot sg_read_hardware_snapshot(void) {
    HardwareSnapshot snap;
    memset(&snap, 0, sizeof(snap));

    double temp = 0.0;
    if (read_cpu_temperature(&temp)) {
        snap.cpuTempValid = true;
        snap.cpuTempCelsius = temp;
    }

    read_smc_fan_and_power(&snap);
    read_memory_usage(&snap);
    return snap;
}

// MARK: - Lid State

static bool read_root_domain_flag(CFStringRef key) {
    io_service_t root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"));
    if (!root) return false;
    CFTypeRef value = IORegistryEntryCreateCFProperty(root, key, kCFAllocatorDefault, 0);
    IOObjectRelease(root);
    if (!value) return false;
    bool on = CFGetTypeID(value) == CFBooleanGetTypeID() && CFBooleanGetValue((CFBooleanRef)value);
    CFRelease(value);
    return on;
}

bool sg_lid_closed_should_sleep(void) {
    return read_root_domain_flag(CFSTR("AppleClamshellState"))
        && read_root_domain_flag(CFSTR("AppleClamshellCausesSleep"));
}

// MARK: - 4. Top Memory Consuming Apps / Processes (Grouped by .app bundle)

typedef struct {
    char key[512];
    char name[128];
    char bundlePath[512];
    uint64_t bytes;
    int32_t procCount;
    int32_t pidCount;
    int32_t pids[SG_MAX_PIDS_PER_APP];
} AggregatedMemApp;

static int cmp_agg_desc(const void *a, const void *b) {
    const AggregatedMemApp *ea = (const AggregatedMemApp *)a;
    const AggregatedMemApp *eb = (const AggregatedMemApp *)b;
    if (eb->bytes > ea->bytes) return 1;
    if (eb->bytes < ea->bytes) return -1;
    return 0;
}

TopMemoryList sg_read_top_memory_apps(int32_t maxItems) {
    TopMemoryList result;
    memset(&result, 0, sizeof(result));
    if (maxItems <= 0) return result;
    if (maxItems > SG_TOP_MEMORY_MAX) maxItems = SG_TOP_MEMORY_MAX;

    int bufSize = proc_listpids(PROC_ALL_PIDS, 0, NULL, 0);
    if (bufSize <= 0) return result;

    int maxPids = bufSize / (int)sizeof(pid_t) + 64;
    pid_t *pids = (pid_t *)calloc((size_t)maxPids, sizeof(pid_t));
    if (!pids) return result;

    int actualBytes = proc_listpids(PROC_ALL_PIDS, 0, pids, maxPids * (int)sizeof(pid_t));
    int pidCount = actualBytes / (int)sizeof(pid_t);

    const int maxGroups = 512;
    AggregatedMemApp *groups = (AggregatedMemApp *)calloc((size_t)maxGroups, sizeof(AggregatedMemApp));
    if (!groups) {
        free(pids);
        return result;
    }
    int groupCount = 0;

    for (int i = 0; i < pidCount; i++) {
        pid_t pid = pids[i];
        if (pid <= 0) continue;

        struct rusage_info_v4 ru;
        if (proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)&ru) != 0) continue;
        if (ru.ri_phys_footprint == 0) continue;

        char pathBuf[PROC_PIDPATHINFO_MAXSIZE];
        memset(pathBuf, 0, sizeof(pathBuf));

        char bundlePath[512];
        char displayName[128];
        char groupKey[512];
        bundlePath[0] = '\0';
        displayName[0] = '\0';
        groupKey[0] = '\0';

        if (proc_pidpath(pid, pathBuf, sizeof(pathBuf)) > 0) {
            // Find outermost ".app/" in executable path so Electron/browser helpers group under parent app
            const char *appPos = strstr(pathBuf, ".app/");
            if (appPos) {
                size_t bLen = (size_t)((appPos + 4) - pathBuf);
                if (bLen >= sizeof(bundlePath)) bLen = sizeof(bundlePath) - 1;
                memcpy(bundlePath, pathBuf, bLen);
                bundlePath[bLen] = '\0';

                const char *slash = appPos;
                while (slash > pathBuf && *slash != '/') slash--;
                if (*slash == '/') slash++;
                size_t nLen = (size_t)(appPos - slash);
                if (nLen >= sizeof(displayName)) nLen = sizeof(displayName) - 1;
                memcpy(displayName, slash, nLen);
                displayName[nLen] = '\0';

                strncpy(groupKey, bundlePath, sizeof(groupKey) - 1);
            } else {
                const char *base = strrchr(pathBuf, '/');
                const char *procBase = base ? (base + 1) : pathBuf;
                strncpy(displayName, procBase, sizeof(displayName) - 1);
                strncpy(groupKey, displayName, sizeof(groupKey) - 1);
            }
        } else {
            proc_name(pid, displayName, (uint32_t)sizeof(displayName));
            strncpy(groupKey, displayName, sizeof(groupKey) - 1);
        }

        if (displayName[0] == '\0' || groupKey[0] == '\0') continue;

        int found = -1;
        for (int g = 0; g < groupCount; g++) {
            if (strcmp(groups[g].key, groupKey) == 0) {
                found = g;
                break;
            }
        }

        if (found >= 0) {
            groups[found].bytes += ru.ri_phys_footprint;
            groups[found].procCount += 1;
            if (groups[found].pidCount < SG_MAX_PIDS_PER_APP) {
                groups[found].pids[groups[found].pidCount++] = (int32_t)pid;
            }
        } else if (groupCount < maxGroups) {
            AggregatedMemApp *entry = &groups[groupCount++];
            strncpy(entry->key, groupKey, sizeof(entry->key) - 1);
            strncpy(entry->name, displayName, sizeof(entry->name) - 1);
            strncpy(entry->bundlePath, bundlePath, sizeof(entry->bundlePath) - 1);
            entry->bytes = ru.ri_phys_footprint;
            entry->procCount = 1;
            entry->pidCount = 1;
            entry->pids[0] = (int32_t)pid;
        }
    }

    qsort(groups, (size_t)groupCount, sizeof(AggregatedMemApp), cmp_agg_desc);

    int outCount = groupCount < maxItems ? groupCount : maxItems;
    result.count = outCount;
    for (int i = 0; i < outCount; i++) {
        TopMemoryItem *dst = &result.items[i];
        strncpy(dst->name, groups[i].name, sizeof(dst->name) - 1);
        strncpy(dst->bundlePath, groups[i].bundlePath, sizeof(dst->bundlePath) - 1);
        dst->bytes = groups[i].bytes;
        dst->procCount = groups[i].procCount;
        dst->pidCount = groups[i].pidCount;
        for (int p = 0; p < groups[i].pidCount && p < SG_MAX_PIDS_PER_APP; p++) {
            dst->pids[p] = groups[i].pids[p];
        }
    }

    free(groups);
    free(pids);
    return result;
}
