#ifndef MAC_SENSORS_H
#define MAC_SENSORS_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct {
    uint32_t user;
    uint32_t system;
    uint32_t idle;
    uint32_t nice;
} MacCPUTicks;

typedef struct {
    int32_t pid;
    uint64_t startSeconds;
    uint64_t startMicroseconds;
    uint64_t cpuTicks;
    char name[64];
} MacProcessTicks;

double mac_process_tick_seconds(void);
bool mac_read_cpu_ticks(MacCPUTicks *ticks);
MacProcessTicks *mac_copy_process_ticks(size_t *count);
void mac_free_process_ticks(MacProcessTicks *processes);

typedef struct MacTemperatureSensors MacTemperatureSensors;

MacTemperatureSensors *mac_open_temperature_sensors(void);
void mac_close_temperature_sensors(MacTemperatureSensors *sensors);
bool mac_read_cpu_temperature(MacTemperatureSensors *sensors, double *celsius, char key[5]);

#endif
