#include <stdio.h>
#include <string.h>
#include "lz4.h"
int main(void) {
    const char input[] = "Apelin Swift59 archive source roundtrip: aaaaabbbbbccccc";
    char encoded[256], decoded[256];
    int n = LZ4_compress_default(input, encoded, sizeof(input), sizeof(encoded));
    if (n <= 0) return 1;
    int got = LZ4_decompress_safe(encoded, decoded, n, sizeof(decoded));
    if (got != sizeof(input) || memcmp(input, decoded, sizeof(input))) return 2;
    if (LZ4_decompress_safe(encoded, decoded, n, 1) >= 0) return 3;
    puts("LZ4 source roundtrip and insufficient-output negative test: PASS (Linux only)");
    return 0;
}
