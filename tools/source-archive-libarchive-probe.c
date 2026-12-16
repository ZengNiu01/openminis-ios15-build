/* Executable libarchive API/control-flow probe, NOT a Swift/XPC test.
 * Uses the production allowlist registration/detection/read/close sequence.
 * raw mode drains the full decoded stream (including TAR EOF padding).
 */
#include <archive.h>
#include <archive_entry.h>
#include <stdio.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <zlib.h>
static int gzip_check(const char *path) {
    FILE *f=fopen(path,"rb"); if (!f) return 1;
    z_stream z={0}; unsigned char in[65536],out[65536];
    if (inflateInit2(&z,31)!=Z_OK) { fclose(f); return 1; }
    int ended=0, error=0; int64_t total=0;
    while (!ended && !error) {
        size_t n=fread(in,1,sizeof in,f); if (!n) { error=1; break; }
        z.next_in=in; z.avail_in=(uInt)n;
        do {
            z.next_out=out; z.avail_out=sizeof out;
            int r=inflate(&z,Z_NO_FLUSH); total+=(int64_t)(sizeof out-z.avail_out);
            if (r==Z_BUF_ERROR && !z.avail_in && z.avail_out==sizeof out) break;
            if ((r!=Z_OK && r!=Z_STREAM_END) || total>(640LL<<20)) { error=1; break; }
            if (r==Z_STREAM_END) { error=z.avail_in!=0 || fgetc(f)!=EOF; ended=1; break; }
        } while (z.avail_in || !z.avail_out);
    }
    inflateEnd(&z); fclose(f); return error || !ended;
}
static int fail(struct archive *a, const char *where) {
    fprintf(stderr, "%s: %s\n", where, archive_error_string(a) ? archive_error_string(a) : "policy mismatch");
    archive_read_free(a); return 1;
}
int main(int argc, char **argv) {
    if (argc != 4) return 2;
    if (!strcmp(argv[2], "gzip") && gzip_check(argv[3])) { fputs("gzip integrity check failed\n",stderr); return 1; }
    int raw = !strcmp(argv[1], "raw"), expected = ARCHIVE_FILTER_NONE, r;
    struct archive *a = archive_read_new();
    if (!strcmp(argv[2], "gzip")) { expected=ARCHIVE_FILTER_GZIP; r=archive_read_support_filter_gzip(a); }
    else if (!strcmp(argv[2], "xz")) { expected=ARCHIVE_FILTER_XZ; r=archive_read_support_filter_xz(a); }
    else if (!strcmp(argv[2], "bzip2")) { expected=ARCHIVE_FILTER_BZIP2; r=archive_read_support_filter_bzip2(a); }
    else if (!strcmp(argv[2], "zstd")) { expected=ARCHIVE_FILTER_ZSTD; r=archive_read_support_filter_zstd(a); }
    else r=archive_read_support_filter_none(a);
    if (r != ARCHIVE_OK) return fail(a,"register filter");
    int container = !strcmp(argv[2],"zip") ? ARCHIVE_FORMAT_ZIP : ARCHIVE_FORMAT_TAR;
    r=raw ? archive_read_support_format_raw(a) : container==ARCHIVE_FORMAT_ZIP ? archive_read_support_format_zip(a) : archive_read_support_format_tar(a);
    if (r != ARCHIVE_OK || archive_read_open_filename(a,argv[3],1<<20)!=ARCHIVE_OK) return fail(a,"open");
    struct archive_entry *entry; int entries=0; int64_t bytes=0;
    while ((r=archive_read_next_header(a,&entry))!=ARCHIVE_EOF) {
        if (r!=ARCHIVE_OK) return fail(a,"header");
        if ((archive_format(a)&ARCHIVE_FORMAT_BASE_MASK)!=(raw?ARCHIVE_FORMAT_RAW:container) || archive_filter_code(a,0)!=expected || archive_filter_count(a)!=(expected?2:1)) return fail(a,"detected format/filter");
        char buffer[65536]; la_ssize_t count; int64_t actual=0;
        while ((count=archive_read_data(a,buffer,sizeof buffer))>0) { actual+=count; if (actual>(640LL<<20)) return fail(a,"quota"); }
        if (count<0) return fail(a,"payload");
        if (!raw && archive_entry_filetype(entry)==AE_IFREG && actual!=archive_entry_size(entry)) return fail(a,"size");
        bytes+=actual; entries++;
    }
    struct stat st; if (stat(argv[3], &st)) return fail(a,"stat");
    int64_t consumed=archive_filter_bytes(a,-1);
    if (raw && consumed!=st.st_size) return fail(a,"unconsumed compressed bytes");
    if (archive_read_close(a)!=ARCHIVE_OK) return fail(a,"close");
    printf("{\"entries\":%d,\"bytes\":%lld,\"inputConsumed\":%lld,\"version\":\"%s\"}\n",entries,(long long)bytes,(long long)consumed,archive_version_string());
    archive_read_free(a); return 0;
}
