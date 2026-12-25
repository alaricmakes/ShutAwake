#ifndef HARDWARE_BRIDGE_H
#define HARDWARE_BRIDGE_H

#include <stdbool.h>
#include <stdint.h>

typedef struct {
    bool cpuTempValid;
    double cpuTempCelsius;

    int32_t fanCount;
    bool fanStopped;
    double fanRPM;
    double fanMaxRPM;
    double fanPercent;

    bool powerValid;
    double systemWatts;
    bool isOnACPower;
    bool batteryValid;
    double batteryPercent;

    bool memoryValid;
    double memoryUsedGB;
    double memoryTotalGB;
    double memoryPercent;
} HardwareSnapshot;

HardwareSnapshot sg_read_hardware_snapshot(void);

// True when the lid is shut and nothing (such as an external display) keeps the Mac in use.
bool sg_lid_closed_should_sleep(void);

#define SG_TOP_MEMORY_MAX 8
#define SG_MAX_PIDS_PER_APP 32

typedef struct {
    char name[128];
    char bundlePath[512];
    uint64_t bytes;
    int32_t procCount;
    int32_t pidCount;
    int32_t pids[SG_MAX_PIDS_PER_APP];
} TopMemoryItem;

typedef struct {
    int32_t count;
    TopMemoryItem items[SG_TOP_MEMORY_MAX];
} TopMemoryList;

TopMemoryList sg_read_top_memory_apps(int32_t maxItems);

#endif /* HARDWARE_BRIDGE_H */
