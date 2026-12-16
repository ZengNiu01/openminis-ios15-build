/* Host-only logging adapter for the standalone fakefs converter.
 * The converter has no emulator task state or kernel log ring. Preserve
 * diagnostics on stderr and fatal-error aborts; no fakefs operation is stubbed.
 * Never link this file into Minis, the emulator or the device kernel library.
 */
#include <stdio.h>
#include <stdarg.h>
#include <stdlib.h>
void ish_printk(const char *format, ...) {
    va_list args; va_start(args, format); vfprintf(stderr, format, args); va_end(args);
}
_Noreturn void die(const char *format, ...) {
    va_list args; va_start(args, format); vfprintf(stderr, format, args); va_end(args);
    fputc('\n', stderr); abort();
}
