#include "MacSensors.h"

#include <IOKit/IOKitLib.h>
#include <libproc.h>
#include <mach/mach.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <sys/proc_info.h>
#include <sys/sysctl.h>

double mac_process_tick_seconds(void) {
    // libproc reports task CPU time in the host's Mach timebase.
    uint64_t frequency = 0;
    size_t size = sizeof(frequency);
    if (sysctlbyname("hw.tbfrequency", &frequency, &size, NULL, 0) == 0 && frequency > 0) {
        return 1.0 / (double)frequency;
    }
    mach_timebase_info_data_t timebase;
    if (mach_timebase_info(&timebase) != KERN_SUCCESS || timebase.denom == 0) return 0;
    return ((double)timebase.numer / timebase.denom) / 1e9;
}

bool mac_read_cpu_ticks(MacCPUTicks *ticks) {
    host_cpu_load_info_data_t load;
    mach_msg_type_number_t count = HOST_CPU_LOAD_INFO_COUNT;
    host_t host = mach_host_self();
    kern_return_t result = host_statistics(host, HOST_CPU_LOAD_INFO, (host_info_t)&load, &count);
    mach_port_deallocate(mach_task_self(), host);
    if (result != KERN_SUCCESS) return false;

    *ticks = (MacCPUTicks) {
        .user = load.cpu_ticks[CPU_STATE_USER],
        .system = load.cpu_ticks[CPU_STATE_SYSTEM],
        .idle = load.cpu_ticks[CPU_STATE_IDLE],
        .nice = load.cpu_ticks[CPU_STATE_NICE],
    };
    return true;
}

MacProcessTicks *mac_copy_process_ticks(size_t *count) {
    *count = 0;
    int bytes = proc_listpids(PROC_ALL_PIDS, 0, NULL, 0);
    if (bytes <= 0) return NULL;

    // Leave space for processes launched between the two calls.
    int capacity = bytes + 256 * (int)sizeof(pid_t);
    pid_t *pids = calloc(1, (size_t)capacity);
    if (!pids) return NULL;

    bytes = proc_listpids(PROC_ALL_PIDS, 0, pids, capacity);
    if (bytes <= 0) {
        free(pids);
        return NULL;
    }

    int pidCount = bytes / (int)sizeof(pid_t);
    MacProcessTicks *processes = calloc((size_t)pidCount, sizeof(*processes));
    if (!processes) {
        free(pids);
        return NULL;
    }

    for (int i = 0; i < pidCount; i++) {
        if (pids[i] <= 0) continue;
        struct proc_taskallinfo info;
        int size = proc_pidinfo(pids[i], PROC_PIDTASKALLINFO, 0, &info, sizeof(info));
        if (size != sizeof(info)) continue;

        MacProcessTicks *entry = &processes[(*count)++];
        entry->pid = pids[i];
        entry->startSeconds = info.pbsd.pbi_start_tvsec;
        entry->startMicroseconds = info.pbsd.pbi_start_tvusec;
        entry->cpuTicks = info.ptinfo.pti_total_user + info.ptinfo.pti_total_system;
        const char *name = info.pbsd.pbi_name[0] ? info.pbsd.pbi_name : info.pbsd.pbi_comm;
        size_t length = info.pbsd.pbi_name[0] ? sizeof(info.pbsd.pbi_name) : sizeof(info.pbsd.pbi_comm);
        memcpy(entry->name, name, length < sizeof(entry->name) - 1 ? length : sizeof(entry->name) - 1);
    }

    free(pids);
    return processes;
}

void mac_free_process_ticks(MacProcessTicks *processes) {
    free(processes);
}

// AppleSMC's read-only IOKit interchange structure. The explicit padding keeps
// kernel offsets stable on both supported macOS architectures.
typedef struct {
    uint32_t size;
    uint32_t type;
    uint8_t attributes;
    uint8_t padding[3];
} SMCKeyInfo;

typedef struct {
    uint32_t key;
    uint8_t version[6];
    uint8_t versionPadding[2];
    uint8_t powerLimits[16];
    SMCKeyInfo info;
    uint8_t result;
    uint8_t status;
    uint8_t command;
    uint8_t commandPadding;
    uint32_t argument;
    uint8_t bytes[32];
} SMCRequest;

_Static_assert(sizeof(SMCRequest) == 80, "Invalid AppleSMC request size");

#define SMC_KEY(a, b, c, d) ((uint32_t)(a) << 24 | (uint32_t)(b) << 16 | (uint32_t)(c) << 8 | (uint32_t)(d))

typedef struct {
    uint32_t key;
    SMCKeyInfo info;
} SMCSensor;

struct MacTemperatureSensors {
    io_connect_t connection;
    size_t count;
    SMCSensor sensors[20];
};

static bool smc_call(io_connect_t connection, const SMCRequest *request, SMCRequest *response) {
    size_t size = sizeof(*response);
    memset(response, 0, size);
    return IOConnectCallStructMethod(connection, 2, request, sizeof(*request), response, &size)
        == KERN_SUCCESS && size == sizeof(*response) && response->result == 0;
}

static const char *const m1[] = {
    "Tp01", "Tp05", "Tp09", "Tp0D", "Tp0H", "Tp0L", "Tp0P", "Tp0T", "Tp0X", "Tp0b", NULL
};
static const char *const m2[] = {
    "Tp01", "Tp05", "Tp09", "Tp0D", "Tp0X", "Tp0b", "Tp0f", "Tp0j", "Tp1h", "Tp1l", "Tp1p", "Tp1t", NULL
};
static const char *const m4[] = {
    "Tp01", "Tp05", "Tp09", "Tp0D", "Tp0V", "Tp0Y", "Tp0b", "Tp0e",
    "Te05", "Te09", "Te0H", "Te0S", NULL
};
static const char *const intel[] = { "TC0P", "TC0D", "TC0E", "TC0F", NULL };

static const char *const *cpu_sensor_keys(void) {
    char chip[128] = {0};
    size_t length = sizeof(chip) - 1;
    if (sysctlbyname("machdep.cpu.brand_string", chip, &length, NULL, 0) != 0) return NULL;

    if (strncmp(chip, "Apple M4", 8) == 0) return m4;
    if (strncmp(chip, "Apple M2", 8) == 0) return m2;
    if (strncmp(chip, "Apple M1", 8) == 0) return m1;
    if (strstr(chip, "Intel")) return intel;
    return NULL;
}

MacTemperatureSensors *mac_open_temperature_sensors(void) {
    const char *const *keys = cpu_sensor_keys();
    if (!keys) return NULL;

    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (service == IO_OBJECT_NULL) return NULL;

    io_connect_t connection = IO_OBJECT_NULL;
    kern_return_t result = IOServiceOpen(service, mach_task_self(), 0, &connection);
    IOObjectRelease(service);
    if (result != KERN_SUCCESS) return NULL;

    MacTemperatureSensors *sensors = calloc(1, sizeof(*sensors));
    if (!sensors) {
        IOServiceClose(connection);
        return NULL;
    }

    sensors->connection = connection;
    for (; *keys; keys++) {
        const char *key = *keys;
        SMCRequest request = { .key = SMC_KEY(key[0], key[1], key[2], key[3]), .command = 9 };
        SMCRequest response;
        if (!smc_call(connection, &request, &response)) continue;
        SMCKeyInfo info = response.info;
        bool isFloat = info.type == SMC_KEY('f', 'l', 't', ' ') && info.size == 4;
        bool isFixed = info.type == SMC_KEY('s', 'p', '7', '8') && info.size == 2;
        if (isFloat || isFixed) {
            sensors->sensors[sensors->count++] = (SMCSensor) { request.key, info };
        }
    }
    return sensors;
}

void mac_close_temperature_sensors(MacTemperatureSensors *sensors) {
    if (!sensors) return;
    IOServiceClose(sensors->connection);
    free(sensors);
}

bool mac_read_cpu_temperature(MacTemperatureSensors *sensors, double *celsius, char key[5]) {
    if (!sensors) return false;
    double highest = -INFINITY;
    uint32_t hottestKey = 0;

    for (size_t i = 0; i < sensors->count; i++) {
        SMCSensor sensor = sensors->sensors[i];
        SMCRequest request = { .key = sensor.key, .info = sensor.info, .command = 5 };
        SMCRequest response;
        if (!smc_call(sensors->connection, &request, &response)) continue;
        double value;
        if (sensor.info.size == 4) {
            float reading;
            memcpy(&reading, response.bytes, sizeof(reading));
            if (reading == 40.0f) continue; // Known placeholder on some Apple Silicon readings.
            value = reading;
        } else {
            int16_t reading = (int16_t)((response.bytes[0] << 8) | response.bytes[1]);
            value = reading / 256.0;
        }

        if (isfinite(value) && value >= 10 && value <= 125 && value > highest) {
            highest = value;
            hottestKey = sensor.key;
        }
    }

    if (!hottestKey) return false;
    *celsius = highest;
    for (int index = 0; index < 4; index++) {
        key[index] = (char)(hottestKey >> (24 - index * 8));
    }
    key[4] = '\0';
    return true;
}
