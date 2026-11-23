// Minimal AppleSMC transport for fan telemetry and fan target control.
//
// The fan keys and mode sequence are the common AppleSMC interface also used by
// FanBar (GPL-3.0) and other fan utilities. This is an independent implementation
// written for VibeDeck; no FanBar source code is copied here.
//
// macOS does not publish an API for the SMC fan keys, but the external-method
// ABI below is the long-standing interface used by fan utilities. Reads work as
// the logged-in user; writes to F0Md / F0Tg need root, so the app runs its
// --fan-set / --fan-auto entry points through the system authorization prompt.

#include "FanSMC.h"

#include <IOKit/IOKitLib.h>
#include <pthread.h>
#include <string.h>

typedef struct {
    uint8_t major;
    uint8_t minor;
    uint8_t build;
    uint8_t reserved;
    uint16_t release;
} VGSMCVersion;

typedef struct {
    uint16_t version;
    uint16_t length;
    uint32_t cpuLimit;
    uint32_t gpuLimit;
    uint32_t memoryLimit;
} VGSMCLimitData;

typedef struct {
    uint32_t dataSize;
    uint32_t dataType;
    uint8_t dataAttributes;
} VGSMCKeyInfo;

typedef struct {
    uint32_t key;
    VGSMCVersion version;
    uint16_t limitDataSize;
    VGSMCLimitData limitData;
    VGSMCKeyInfo keyInfo;
    uint8_t result;
    uint8_t status;
    uint8_t data8;
    uint32_t data32;
    uint8_t bytes[32];
} VGSMCParam;

enum {
    VG_SMC_GET_KEY_INFO = 9,
    VG_SMC_READ_BYTES = 5,
    VG_SMC_WRITE_BYTES = 6,
    VG_SMC_GET_KEY_FROM_INDEX = 8,
    VG_SMC_METHOD = 2,
    VG_SMC_CACHE_SLOTS = 512,
};

typedef struct {
    uint32_t key;
    VGSMCKeyInfo info;
} VGSMCKeyCacheEntry;

static io_connect_t vg_connection = IO_OBJECT_NULL;
static pthread_mutex_t vg_smc_mutex = PTHREAD_MUTEX_INITIALIZER;
static VGSMCKeyCacheEntry vg_key_cache[VG_SMC_CACHE_SLOTS];

static kern_return_t vg_call(VGSMCParam *input, VGSMCParam *output) {
    size_t size = sizeof(*output);
    return IOConnectCallStructMethod(vg_connection, VG_SMC_METHOD, input, sizeof(*input), output, &size);
}

static int vg_lookup_key_info(uint32_t key, VGSMCKeyInfo *out_info) {
    if (key != 0) {
        uint32_t h = (key * 2654435761u) & (VG_SMC_CACHE_SLOTS - 1);
        for (uint32_t probe = 0; probe < 8; ++probe) {
            uint32_t idx = (h + probe) & (VG_SMC_CACHE_SLOTS - 1);
            if (vg_key_cache[idx].key == key) {
                *out_info = vg_key_cache[idx].info;
                return 0;
            }
            if (vg_key_cache[idx].key == 0) break;
        }
    }
    VGSMCParam input;
    VGSMCParam output;
    memset(&input, 0, sizeof(input));
    memset(&output, 0, sizeof(output));
    input.key = key;
    input.data8 = VG_SMC_GET_KEY_INFO;
    kern_return_t result = vg_call(&input, &output);
    if (result != KERN_SUCCESS) return (int)result;
    if (output.result != 0) return 0x10000 | output.result;
    *out_info = output.keyInfo;
    if (key != 0) {
        uint32_t h = (key * 2654435761u) & (VG_SMC_CACHE_SLOTS - 1);
        for (uint32_t probe = 0; probe < 8; ++probe) {
            uint32_t idx = (h + probe) & (VG_SMC_CACHE_SLOTS - 1);
            if (vg_key_cache[idx].key == 0 || vg_key_cache[idx].key == key) {
                vg_key_cache[idx].key = key;
                vg_key_cache[idx].info = output.keyInfo;
                break;
            }
        }
    }
    return 0;
}

int vg_smc_open(void) {
    pthread_mutex_lock(&vg_smc_mutex);
    if (vg_connection != IO_OBJECT_NULL) {
        pthread_mutex_unlock(&vg_smc_mutex);
        return 0;
    }
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (service == IO_OBJECT_NULL) {
        pthread_mutex_unlock(&vg_smc_mutex);
        return KERN_FAILURE;
    }
    kern_return_t result = IOServiceOpen(service, mach_task_self(), 0, &vg_connection);
    IOObjectRelease(service);
    if (result != KERN_SUCCESS) vg_connection = IO_OBJECT_NULL;
    pthread_mutex_unlock(&vg_smc_mutex);
    return (int)result;
}

void vg_smc_close(void) {
    pthread_mutex_lock(&vg_smc_mutex);
    if (vg_connection != IO_OBJECT_NULL) {
        IOServiceClose(vg_connection);
        vg_connection = IO_OBJECT_NULL;
    }
    memset(vg_key_cache, 0, sizeof(vg_key_cache));
    pthread_mutex_unlock(&vg_smc_mutex);
}

int vg_smc_read(uint32_t key, uint32_t *type, uint32_t *size, uint8_t *bytes) {
    pthread_mutex_lock(&vg_smc_mutex);
    if (vg_connection == IO_OBJECT_NULL) {
        pthread_mutex_unlock(&vg_smc_mutex);
        return KERN_INVALID_ARGUMENT;
    }
    VGSMCKeyInfo info;
    int info_status = vg_lookup_key_info(key, &info);
    if (info_status != 0) {
        pthread_mutex_unlock(&vg_smc_mutex);
        return info_status;
    }

    VGSMCParam input;
    VGSMCParam output;
    memset(&input, 0, sizeof(input));
    memset(&output, 0, sizeof(output));
    input.key = key;
    input.keyInfo = info;
    input.data8 = VG_SMC_READ_BYTES;
    kern_return_t result = vg_call(&input, &output);
    pthread_mutex_unlock(&vg_smc_mutex);
    if (result != KERN_SUCCESS) return (int)result;
    if (output.result != 0) return 0x10000 | output.result;

    if (type != NULL) *type = info.dataType;
    if (size != NULL) *size = info.dataSize;
    if (bytes != NULL) memcpy(bytes, output.bytes, sizeof(output.bytes));
    return 0;
}

int vg_smc_write(uint32_t key, uint32_t type, uint32_t size, const uint8_t *bytes) {
    pthread_mutex_lock(&vg_smc_mutex);
    if (vg_connection == IO_OBJECT_NULL || bytes == NULL || size > 32) {
        pthread_mutex_unlock(&vg_smc_mutex);
        return KERN_INVALID_ARGUMENT;
    }
    VGSMCParam input;
    VGSMCParam output;
    memset(&input, 0, sizeof(input));
    memset(&output, 0, sizeof(output));
    input.key = key;
    input.keyInfo.dataType = type;
    input.keyInfo.dataSize = size;
    input.data8 = VG_SMC_WRITE_BYTES;
    memcpy(input.bytes, bytes, size);
    kern_return_t result = vg_call(&input, &output);
    pthread_mutex_unlock(&vg_smc_mutex);
    if (result != KERN_SUCCESS) return (int)result;
    if (output.result != 0) return 0x10000 | output.result;
    return 0;
}

int vg_smc_key_at(uint32_t index, uint32_t *key) {
    pthread_mutex_lock(&vg_smc_mutex);
    if (vg_connection == IO_OBJECT_NULL || key == NULL) {
        pthread_mutex_unlock(&vg_smc_mutex);
        return KERN_INVALID_ARGUMENT;
    }
    VGSMCParam input;
    VGSMCParam output;
    memset(&input, 0, sizeof(input));
    memset(&output, 0, sizeof(output));
    input.data8 = VG_SMC_GET_KEY_FROM_INDEX;
    input.data32 = index;
    kern_return_t result = vg_call(&input, &output);
    pthread_mutex_unlock(&vg_smc_mutex);
    if (result != KERN_SUCCESS) return (int)result;
    if (output.result != 0) return 0x10000 | output.result;
    *key = output.key;
    return 0;
}
