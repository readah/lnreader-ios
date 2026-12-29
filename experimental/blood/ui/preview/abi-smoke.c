#include "BloodApp.h"
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

// Real generated symbols and archive; no network or simulated UIKit/Metal implementation.
int main(void) {
    assert(blood_thread_enter() == 0);
    const uint8_t library[] = {'L', 'N', 'R', 'U', 1, 0, 0, 0, 0};
    const uint8_t reader[] = {'L', 'N', 'R', 'U', 1, 4, 1, 12, 117};
    const uint8_t invalid[] = {0, 1, 2};
    assert(!blood_ios_open(invalid, sizeof invalid) && !blood_last_trap_code());
    uint64_t a = blood_ios_open(NULL, 0);
    assert(a && !blood_last_trap_code());
    uint64_t b = blood_ios_open(reader, sizeof reader);
    assert(b && a != b && !blood_last_trap_code());
    // Actual exported event path with the host package’s headless fallback; this is not Metal.
    (void)blood_ios_event(a, 2, 0, 320 * 16, 640 * 16, 1, 1, NULL, 0);
    assert(!blood_last_trap_code());
    assert(blood_ios_snapshot(b, NULL, 0) == sizeof reader && !blood_last_trap_code());
    uint8_t short_out[] = {77, 88};
    assert(blood_ios_snapshot(b, short_out, sizeof short_out) == sizeof reader && !blood_last_trap_code());
    assert(short_out[0] == 77 && short_out[1] == 88);
    uint8_t out[sizeof library] = {0};
    assert(blood_ios_snapshot(a, out, sizeof out) == sizeof out && !blood_last_trap_code());
    assert(!memcmp(out, library, sizeof out));
    assert(blood_ios_snapshot(b, out, sizeof out) == sizeof out && !blood_last_trap_code());
    assert(!memcmp(out, reader, sizeof out));
    assert(blood_ios_close(a) && !blood_last_trap_code());
    assert(!blood_ios_event(a, 2, 0, 320 * 16, 640 * 16, 1, 0, NULL, 0) && !blood_last_trap_code());
    assert(!blood_ios_snapshot(a, out, sizeof out) && !blood_last_trap_code());
    assert(!blood_ios_close(a) && !blood_last_trap_code());
    assert(blood_ios_close(b) && !blood_last_trap_code());
    blood_thread_leave();
    puts("UIKit callback ABI: independent handles, canonical restore, short buffers and stale events OK.");
}
