// Link this against the generated static archive. No Swift, live sources or network required.
#include "LNReaderBlood.h"
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

#define REQUIRE(test) do { if (!(test)) { fprintf(stderr, "failed: %s (line %d)\n", #test, __LINE__); exit(1); } } while (0)
static void check_status(uint32_t actual, uint32_t expected) {
    REQUIRE(blood_last_trap_code() == 0);
    REQUIRE(actual == expected);
}

int main(void) {
    REQUIRE(blood_thread_enter() == 0);
    uint32_t abi = lnr_blood_abi_version();
    REQUIRE(blood_last_trap_code() == 0 && abi == 1);
    lnreader_core_FeedSpan span = {0};
    check_status(lnr_blood_chapter_window(1001, 1000, 1, &span), 0);
    REQUIRE(span.total == 1001 && span.start == 501 && span.end == 1001);
    uint64_t pos = UINT64_MAX;
    check_status(lnr_blood_feed_next(&span, 0, &pos), 0);
    REQUIRE(pos == 500);
    check_status(lnr_blood_feed_next(&span, 1, &pos), 2);
    REQUIRE(pos == 500);
    lnreader_core_FeedSpan prior = {0}, expanded = {0}, grown = {0};
    check_status(lnr_blood_chapter_window(1001, pos, 1, &prior), 0);
    check_status(lnr_blood_feed_include(&span, &prior, &expanded), 0);
    REQUIRE(expanded.start == 1 && expanded.end == 1001);
    check_status(lnr_blood_feed_resize(&expanded, 1003, &grown), 0);
    REQUIRE(grown.start == 1 && grown.end == 1003);
    check_status(lnr_blood_chapter_window(5, 5, 1, &grown), 1);
    REQUIRE(grown.total == 1003 && grown.start == 1 && grown.end == 1003);

    // A and B are different scanlators of chapter 2; the repeated A path keeps
    // its first occurrence in normalized order. The host owns all original records.
    const uint8_t keys[] = {'3', 'A', 'B', 'A', '1'};
    const lnreader_core_OrderRow rows[] = {
        {.start=0, .length=1, .number=3}, {.start=1, .length=1, .number=2},
        {.start=2, .length=1, .number=2}, {.start=3, .length=1, .number=2},
        {.start=4, .length=1, .number=1}
    };
    uint64_t result[] = {99, 99, 99, 99, 99}, needed = 77;
    check_status(lnr_blood_normalize_chapters(keys, sizeof(keys), rows, 5, result, 2, &needed), 3);
    REQUIRE(needed == 4 && result[0] == 99 && result[1] == 99);
    check_status(lnr_blood_normalize_chapters(keys, sizeof(keys), rows, 5, result, 5, &needed), 0);
    REQUIRE(needed == 4 && result[0] == 4 && result[1] == 3 && result[2] == 2 && result[3] == 0 && result[4] == 99);
    lnreader_core_OrderRow malformed = {.start = UINT64_MAX, .length = 2};
    check_status(lnr_blood_normalize_chapters(keys, sizeof(keys), &malformed, 1, result, 5, &needed), 1);
    REQUIRE(needed == 4 && result[0] == 4);
    const uint8_t invalid_utf8[] = {0xc0, 0xaf};
    malformed.start = 0;
    check_status(lnr_blood_normalize_chapters(invalid_utf8, 2, &malformed, 1, result, 5, &needed), 1);
    REQUIRE(needed == 4 && result[0] == 4);
    check_status(lnr_blood_normalize_chapters(NULL, 0, NULL, 0, NULL, 0, &needed), 0);
    REQUIRE(needed == 0);
    // This ABI inspects plaintext JSON only; an envelope is not JSON and cannot
    // accidentally open a database or substitute for explicit decryption/import.
    static const uint8_t snapshot[] =
        "{\"version\":2,\"createdAt\":42.5,\"entries\":[],"
        "\"categories\":[{\"name\":\"favorites\",\"order\":0,\"flags\":0}],"
        "\"preferences\":\"AA==\",\"localFiles\":{\"book/ch1.txt\":\"YQ==\"}}";
    lnreader_persistence_ArchiveCounts counts = {99, 99, 99, 99};
    check_status(lnr_blood_inspect_snapshot_json(snapshot, sizeof(snapshot) - 1, &counts), 0);
    REQUIRE(counts.entries == 0 && counts.chapters == 0 && counts.categories == 1 && counts.files == 1);
    check_status(lnr_blood_inspect_snapshot_json((const uint8_t *)"LNRB", 4, &counts), 1);
    REQUIRE(counts.categories == 1 && counts.files == 1);
    blood_thread_leave();
    puts("PASS: native LNReader Blood chapter and plaintext archive ABI");
    return 0;
}
