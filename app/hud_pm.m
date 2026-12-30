#import "hud_pm.h"

#import "demo_target.h"
#import "krw.h"
#import "krw_private.h"

#import <string.h>
#import <unistd.h>

// Live task/pmap offsets verified by Terminus's socket carrier setup
// (sources/krw/krw_socket.m) on the supported 24B156 kernels.
static const uint64_t kHudTaskMapOffset = 0x28;
static const uint64_t kHudVMMapPmapOffset = 0x58;
static const uint64_t kHudPmapRootVAOffset = 0;
static const uint64_t kHudPmapRootPAOffset = 8;

static const uint64_t kHudPageSize = 0x4000ULL;
static const uint64_t kHudPageMask = 0x3fffULL;
static const uint64_t kHudTableMask = 0x0000ffffffffc000ULL;
static const uint64_t kHudBlockMask = 0x0000fffffe000000ULL;
static const uint64_t kHudBlockOffsetMask = 0x1ffffffULL;
static const uint64_t kHudTagMask = 0x0f00000000000000ULL;
static const uint64_t kHudUserVAMax = 0x7fffffffffULL;
static const uint64_t kHudAperturePrefix = 0xfffffdULL;
static const uint64_t kHudMaxTransfer = 1ULL << 20;
static const unsigned kHudMaxApertureRanges = 64;

typedef struct {
    uint64_t physicalStart;
    uint64_t virtualStart;
    uint64_t pageCount;
    BOOL loaded;
} HudApertureRange;

typedef struct {
    uint32_t vaBits;
    uint64_t countPointerAddress;
    uint64_t tablePointerAddress;
    uint64_t tablePointer;
    unsigned rangeCount;
    BOOL rangeCountLoaded;
    HudApertureRange ranges[kHudMaxApertureRanges];
} HudPMContext;

static volatile uint64_t gHudPMSelfTestWord = 0x4b6e697665734855ULL;

static BOOL HudPMFail(NSString **error, NSString *message) {
    if (error) *error = message;
    return NO;
}

static uint64_t HudPMCanonicalize(uint64_t raw, uint32_t bits) {
    if (bits != 39 && bits != 42) return 0;
    const uint64_t mask = (UINT64_C(1) << bits) - 1;
    uint64_t value = raw & mask;
    if (value & (UINT64_C(1) << (bits - 1))) value |= ~mask;
    return value;
}

static uint64_t HudPMPointerForAccess(uint64_t raw, uint32_t bits) {
    const uint64_t canonical = HudPMCanonicalize(raw, bits);
    return bits == 42 ?
        (canonical & ~kHudTagMask) | (raw & kHudTagMask) : canonical;
}

static BOOL HudPMIsAperturePointer(uint64_t value, uint32_t bits) {
    return bits == 42 && value != 0 && value != UINT64_MAX &&
        (value >> 40) == kHudAperturePrefix;
}

static BOOL HudPMIsKernelPointer(uint64_t value, uint32_t bits) {
    const uint64_t canonical = HudPMCanonicalize(value, bits);
    if (!canonical) return NO;
    const uint64_t top = canonical >> 32;
    return bits == 39 ?
        (top >= UINT64_C(0xffffffc0) && top <= UINT64_C(0xfffffff0)) :
        (top >= UINT64_C(0xfffffc00) && top <= UINT64_C(0xfffffeff));
}

static uint64_t HudPMMappingPointer(uint64_t raw, uint32_t bits) {
    return HudPMIsAperturePointer(raw, bits) ?
        raw : HudPMPointerForAccess(raw, bits);
}

static BOOL HudPMIsMappingPointer(uint64_t value, uint32_t bits) {
    return HudPMIsAperturePointer(value, bits) ||
        HudPMIsKernelPointer(value, bits);
}

static BOOL HudPMRead64(uint64_t address, uint64_t *value) {
    return krw_kreadbuf(address, value, sizeof(*value)) == KRWStatusOK;
}

static BOOL HudPMReadPointer(uint64_t address, uint32_t bits,
                             uint64_t *value) {
    uint64_t raw = 0;
    if (!HudPMRead64(address, &raw)) return NO;
    uint64_t resolved = HudPMPointerForAccess(raw, bits);
    if (!HudPMIsKernelPointer(resolved, bits)) return NO;
    *value = resolved;
    return YES;
}

static BOOL HudPMLoadApertureRanges(HudPMContext *context, NSString **error) {
    if (context->rangeCountLoaded) return YES;
    uint64_t countPointer = 0, countWord = 0;
    uint64_t tablePointer = 0;
    if (!HudPMReadPointer(context->countPointerAddress, context->vaBits,
                          &countPointer) ||
        !HudPMRead64(countPointer, &countWord) ||
        !HudPMReadPointer(context->tablePointerAddress, context->vaBits,
                          &tablePointer)) {
        return HudPMFail(error,
            @"physical-aperture globals could not be read");
    }
    if (countWord == 0 || countWord > kHudMaxApertureRanges) {
        return HudPMFail(error, [NSString stringWithFormat:
            @"physical-aperture range count is invalid: %llu", countWord]);
    }
    if (!HudPMIsMappingPointer(tablePointer, context->vaBits)) {
        return HudPMFail(error,
            @"physical-aperture range table pointer is invalid");
    }
    context->tablePointer = tablePointer;
    context->rangeCount = (unsigned)countWord;
    context->rangeCountLoaded = YES;
    return YES;
}

static BOOL HudPMMapPhysical(HudPMContext *context, uint64_t physical,
                             uint64_t *alias, NSString **error) {
    if (!physical || (physical & kHudPageMask) != 0 ||
        (physical >> 48) != 0) {
        return HudPMFail(error, [NSString stringWithFormat:
            @"physical address 0x%016llx is not a 16 KiB page", physical]);
    }
    if (!HudPMLoadApertureRanges(context, error)) return NO;
    for (unsigned index = 0; index < context->rangeCount; ++index) {
        HudApertureRange *range = &context->ranges[index];
        uint64_t entry = context->tablePointer + (uint64_t)index * 24;
        if (!range->loaded) {
            uint64_t start = 0, virtualStartRaw = 0, pageCount = 0;
            if (!HudPMRead64(entry, &start) ||
                !HudPMRead64(entry + 8, &virtualStartRaw) ||
                !HudPMRead64(entry + 16, &pageCount)) {
                return HudPMFail(error,
                    @"physical-aperture range entry could not be read");
            }
            uint64_t virtualStart =
                HudPMMappingPointer(virtualStartRaw, context->vaBits);
            if (!HudPMIsMappingPointer(virtualStart, context->vaBits) ||
                (virtualStart & kHudPageMask) != 0) {
                return HudPMFail(error,
                    @"physical-aperture mapped start is invalid");
            }
            range->physicalStart = start;
            range->virtualStart = virtualStart;
            range->pageCount = pageCount;
            range->loaded = YES;
        }
        uint64_t span = 0, end = 0;
        if (!range->physicalStart ||
            (range->physicalStart & kHudPageMask) != 0 ||
            range->pageCount == 0 || range->pageCount > 0x100000 ||
            __builtin_mul_overflow(range->pageCount, kHudPageSize, &span) ||
            __builtin_add_overflow(range->physicalStart, span, &end)) {
            return HudPMFail(error,
                @"physical-aperture range bounds are invalid");
        }
        if (physical < range->physicalStart || physical >= end) continue;
        uint64_t mapped = 0;
        if (__builtin_add_overflow(range->virtualStart,
                                   physical - range->physicalStart,
                                   &mapped) ||
            !HudPMIsMappingPointer(mapped, context->vaBits)) {
            return HudPMFail(error,
                @"physical-aperture alias is outside the kernel space");
        }
        *alias = mapped;
        return YES;
    }
    return HudPMFail(error, [NSString stringWithFormat:
        @"physical page 0x%016llx is absent from the aperture ranges",
        physical]);
}

static BOOL HudPMResolveTask(pid_t pid, const RCDemoLayout *layout,
                             HudPMContext *context, uint64_t *task,
                             NSString **error) {
    uint64_t proc = 0;
    NSString *resolveError = nil;
    if (!RCDemoResolveProcByPID(pid, &proc, &resolveError)) {
        return HudPMFail(error, resolveError ?:
            [NSString stringWithFormat:@"PID %d was not found", pid]);
    }
    uint64_t procRO = 0;
    if (!HudPMReadPointer(proc + layout->proc_ro, context->vaBits, &procRO) ||
        !HudPMReadPointer(procRO + layout->proc_ro_task, context->vaBits,
                          task)) {
        return HudPMFail(error, [NSString stringWithFormat:
            @"proc 0x%016llx -> proc_ro -> task did not resolve", proc]);
    }
    return YES;
}

static BOOL HudPMResolveRoot(HudPMContext *context, uint64_t task,
                             uint64_t *rootVA, uint64_t *rootPA,
                             NSString **error) {
    uint64_t map = 0, pmap = 0, rawRootVA = 0, rootPhysical = 0;
    if (!HudPMReadPointer(task + kHudTaskMapOffset, context->vaBits, &map) ||
        !HudPMReadPointer(map + kHudVMMapPmapOffset, context->vaBits, &pmap) ||
        !HudPMRead64(pmap + kHudPmapRootVAOffset, &rawRootVA) ||
        !HudPMRead64(pmap + kHudPmapRootPAOffset, &rootPhysical)) {
        return HudPMFail(error, [NSString stringWithFormat:
            @"task 0x%016llx map/pmap root did not resolve", task]);
    }
    uint64_t rootVirtual = HudPMMappingPointer(rawRootVA, context->vaBits);
    if (!HudPMIsMappingPointer(rootVirtual, context->vaBits) ||
        !rootPhysical || (rootPhysical & kHudPageMask) != 0 ||
        (rootVirtual & kHudPageMask) != 0) {
        return HudPMFail(error, [NSString stringWithFormat:
            @"pmap root is invalid raw=0x%016llx pa=0x%016llx",
            rawRootVA, rootPhysical]);
    }
    *rootVA = rootVirtual;
    *rootPA = rootPhysical;
    return YES;
}

static BOOL HudPMTranslate(HudPMContext *context, uint64_t rootVA,
                           uint64_t va, uint64_t *physical, NSString **error) {
    static const unsigned shifts[3] = {36, 25, 14};
    const uint64_t indexMasks[3] = {
        context->vaBits == 42 ? UINT64_C(0x3f) : UINT64_C(0x7),
        UINT64_C(0x7ff),
        UINT64_C(0x7ff),
    };
    uint64_t table = rootVA;
    for (unsigned level = 0; level < 3; ++level) {
        uint64_t index = (va >> shifts[level]) & indexMasks[level];
        uint64_t entry = table + index * 8;
        uint64_t leaf = 0;
        if (!HudPMRead64(entry, &leaf)) {
            return HudPMFail(error, [NSString stringWithFormat:
                @"page-table entry read failed at level %u for 0x%016llx",
                level, va]);
        }
        uint64_t kind = leaf & 3ULL;
        if (level == 1 && kind == 1) {
            // 32 MiB block descriptor in the 16 KiB granule page table.
            uint64_t base = leaf & kHudBlockMask;
            if (!base) {
                return HudPMFail(error, [NSString stringWithFormat:
                    @"page-table block descriptor is empty for 0x%016llx",
                    va]);
            }
            *physical = base | (va & kHudBlockOffsetMask);
            return YES;
        }
        if (kind != 3) {
            return HudPMFail(error, [NSString stringWithFormat:
                @"page-table entry at level %u is invalid (0x%016llx) for 0x%016llx",
                level, leaf, va]);
        }
        if (level < 2) {
            uint64_t childPhysical = leaf & kHudTableMask;
            uint64_t childTable = 0;
            if (!HudPMMapPhysical(context, childPhysical, &childTable,
                                  error)) {
                return NO;
            }
            table = childTable;
        } else {
            uint64_t pagePhysical = leaf & kHudTableMask;
            if (!pagePhysical) {
                return HudPMFail(error, [NSString stringWithFormat:
                    @"page-table leaf is empty for 0x%016llx", va]);
            }
            *physical = pagePhysical | (va & kHudPageMask);
            return YES;
        }
    }
    return HudPMFail(error, @"page-table walk exceeded three levels");
}

typedef BOOL (^HudPMTranslateCallback)(uint64_t alias, uint64_t va,
                                       size_t chunk, size_t done,
                                       NSString **error);

static BOOL HudPMForEachRange(pid_t pid, uint64_t address, size_t length,
                              HudPMTranslateCallback callback,
                              NSString **error) {
    if (!krw_is_ready()) {
        return HudPMFail(error, @"KRW is not initialized");
    }
    const RCDemoLayout *layout = RCDemoCurrentLayout();
    if (!layout || RCDemoCurrentTarget() == RCDemoTargetUnsupported) {
        return HudPMFail(error, @"target layout is not resolved");
    }
    if (length == 0) return YES;
    if (length > kHudMaxTransfer) {
        return HudPMFail(error, @"length exceeds the 1 MiB transfer limit");
    }
    uint64_t end = 0;
    if (__builtin_add_overflow(address, (uint64_t)length - 1, &end)) {
        return HudPMFail(error, @"address range overflows");
    }

    HudPMContext context = {0};
    context.vaBits = layout->kernel_va_bits;
    uint64_t task = 0;
    if (!HudPMResolveTask(pid, layout, &context, &task, error)) return NO;
    if (krw_physical_aperture_globals(&context.countPointerAddress,
                                      &context.tablePointerAddress) !=
        KRWStatusOK) {
        return HudPMFail(error, [NSString stringWithFormat:
            @"physical aperture is unavailable: %@", krw_last_error()]);
    }
    uint64_t rootVA = 0, rootPA = 0;
    if (!HudPMResolveRoot(&context, task, &rootVA, &rootPA, error)) return NO;

    size_t done = 0;
    while (done < length) {
        uint64_t va = address + done;
        size_t pageOffset = (size_t)(va & kHudPageMask);
        size_t chunk = length - done;
        size_t room = (size_t)(kHudPageSize - pageOffset);
        if (chunk > room) chunk = room;
        uint64_t physical = 0, pageAlias = 0;
        NSString *stepError = nil;
        if (!HudPMTranslate(&context, rootVA, va, &physical, &stepError) ||
            !HudPMMapPhysical(&context, physical & ~kHudPageMask, &pageAlias,
                              &stepError)) {
            return HudPMFail(error, stepError ?: @"page translation failed");
        }
        uint64_t alias = pageAlias + pageOffset;
        if (!callback(alias, va, chunk, done, &stepError)) {
            return HudPMFail(error, stepError ?: @"memory access failed");
        }
        done += chunk;
    }
    return YES;
}

BOOL HudPMRead(pid_t pid, uint64_t address, size_t length, NSData **output,
               NSString **error) {
    if (output) *output = nil;
    if (error) *error = nil;
    if (!krw_is_ready()) return HudPMFail(error, @"KRW is not initialized");
    if (length == 0) {
        if (output) *output = [NSData data];
        return YES;
    }
    if (length > kHudMaxTransfer) {
        return HudPMFail(error, @"length exceeds the 1 MiB transfer limit");
    }
    uint64_t end = 0;
    if (__builtin_add_overflow(address, (uint64_t)length - 1, &end)) {
        return HudPMFail(error, @"address range overflows");
    }

    // Canonical kernel addresses use the kernel R/W primitive directly.
    if (address >= UINT64_C(0xffff000000000000)) {
        NSMutableData *data = [NSMutableData dataWithLength:length];
        if (!data) return HudPMFail(error, @"allocation failed");
        int status = krw_kreadbuf(address, data.mutableBytes, length);
        if (status != KRWStatusOK) {
            return HudPMFail(error, [NSString stringWithFormat:
                @"kernel read at 0x%016llx failed: %@", address,
                krw_last_error()]);
        }
        if (output) *output = [data copy];
        return YES;
    }
    if (end > kHudUserVAMax) {
        return HudPMFail(error, @"address range is not a user virtual address");
    }

    NSMutableData *data = [NSMutableData dataWithLength:length];
    if (!data) return HudPMFail(error, @"allocation failed");
    uint8_t *bytes = data.mutableBytes;
    BOOL ok = HudPMForEachRange(pid, address, length,
        ^BOOL(uint64_t alias, uint64_t va, size_t chunk, size_t done,
              NSString **stepError) {
            int status = krw_kreadbuf(alias, bytes + done, chunk);
            if (status != KRWStatusOK) {
                if (stepError) *stepError = [NSString stringWithFormat:
                    @"page read at 0x%016llx failed: %@", va,
                    krw_last_error()];
                return NO;
            }
            return YES;
        }, error);
    if (!ok) return NO;
    if (output) *output = [data copy];
    return YES;
}

BOOL HudPMWrite(pid_t pid, uint64_t address, NSData *data, NSString **error) {
    if (error) *error = nil;
    if (!data) return HudPMFail(error, @"missing write data");
    size_t length = data.length;
    if (length == 0) return YES;
    if (!krw_is_ready()) return HudPMFail(error, @"KRW is not initialized");
    if (length > kHudMaxTransfer) {
        return HudPMFail(error, @"length exceeds the 1 MiB transfer limit");
    }
    uint64_t end = 0;
    if (__builtin_add_overflow(address, (uint64_t)length - 1, &end)) {
        return HudPMFail(error, @"address range overflows");
    }
    if (address < UINT64_C(0x1000) || end > kHudUserVAMax) {
        return HudPMFail(error,
            @"pm_write accepts user virtual addresses only");
    }

    const uint8_t *bytes = data.bytes;
    return HudPMForEachRange(pid, address, length,
        ^BOOL(uint64_t alias, uint64_t va, size_t chunk, size_t done,
              NSString **stepError) {
            int status = krw_kwritebuf(alias, bytes + done, chunk);
            if (status != KRWStatusOK) {
                if (stepError) *stepError = [NSString stringWithFormat:
                    @"page write at 0x%016llx failed: %@", va,
                    krw_last_error()];
                return NO;
            }
            uint8_t verify[0x4000];
            if (krw_kreadbuf(alias, verify, chunk) != KRWStatusOK ||
                memcmp(verify, bytes + done, chunk) != 0) {
                if (stepError) *stepError = [NSString stringWithFormat:
                    @"write readback mismatch at 0x%016llx", va];
                return NO;
            }
            return YES;
        }, error);
}

BOOL HudPMSelfTest(NSString **error) {
    if (error) *error = nil;
    const uint64_t original = gHudPMSelfTestWord;
    const uint64_t address = (uint64_t)(uintptr_t)&gHudPMSelfTestWord;
    NSData *output = nil;
    NSString *reason = nil;
    if (!HudPMRead(getpid(), address, sizeof(original), &output, &reason) ||
        output.length != sizeof(original)) {
        return HudPMFail(error, [NSString stringWithFormat:
            @"pm_read self-test failed: %@", reason ?: @"no data"]);
    }
    uint64_t observed = 0;
    [output getBytes:&observed length:sizeof(observed)];
    if (observed != original) {
        return HudPMFail(error, [NSString stringWithFormat:
            @"pm_read self-test mismatch: got=0x%016llx expected=0x%016llx",
            observed, original]);
    }

    uint64_t changed = original ^ UINT64_C(0x0101010101010101);
    NSData *changedData = [NSData dataWithBytes:&changed length:sizeof(changed)];
    if (!HudPMWrite(getpid(), address, changedData, &reason)) {
        return HudPMFail(error, [NSString stringWithFormat:
            @"pm_write self-test failed: %@", reason ?: @"unknown"]);
    }
    if (gHudPMSelfTestWord != changed) {
        return HudPMFail(error,
            @"pm_write self-test did not update the marker");
    }

    NSData *restoreData =
        [NSData dataWithBytes:&original length:sizeof(original)];
    if (!HudPMWrite(getpid(), address, restoreData, &reason)) {
        return HudPMFail(error, [NSString stringWithFormat:
            @"pm_write self-test restore failed: %@", reason ?: @"unknown"]);
    }
    if (gHudPMSelfTestWord != original) {
        return HudPMFail(error, @"pm_write self-test restore mismatch");
    }
    return YES;
}
