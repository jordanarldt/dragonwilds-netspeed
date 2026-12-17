/*
 * netspeed - a small mod for the RuneScape: Dragonwilds dedicated server (Linux)
 *
 * THE PROBLEM
 *   Each autosave sends every player a few hundred KB of character data. Unreal limits how much it
 *   sends each player per second (100,000 bytes by default), so after that burst it holds back
 *   normal updates for 2-4 seconds. Players can see NPCs freeze and then teleport.
 *
 *   The server can allow a higher speed, but each player's game also asks for its own speed
 *   (100,000 by default) and the server uses the lower of the two. Without this mod, every player
 *   would have to edit a config file on their own PC.
 *
 * WHAT THIS DOES
 *   When a player joins, the server does:     speed = min(player's request, MaxClientRate)
 *   With this mod it does:                    speed = MaxClientRate
 *
 *   MaxClientRate is your own setting, so set it too, or nothing will change. In
 *   RSDragonwilds/Saved/Config/LinuxServer/OnlineSubsystemRedpointEOS.ini:
 *
 *     [/Script/RedpointEOSNetworking.RedpointEOSNetDriver]
 *     MaxClientRate=1000000
 *     MaxInternetClientRate=1000000
 *
 * HOW IT WORKS
 *   The server is started with LD_PRELOAD pointing at this library, so Linux loads it into the
 *   server first. It finds the instruction that applies the player's request and replaces it with
 *   "do nothing" (3 bytes), then it's finished. Nothing keeps running in the background.
 *
 * WHAT IT DOESN'T DO
 *   - It never writes to disk. The game's files and your saves are not touched.
 *   - It never opens a network connection, starts a program, or reads player data.
 *   - The only file it opens is the server's own symbol file, read-only.
 *   - It does nothing in any program other than the Dragonwilds server.
 *
 * GAME UPDATES
 *   The instruction is found again at every start, so most updates need no new version. If anything
 *   doesn't look exactly as expected, the mod leaves the server alone and logs why.
 *
 * BUILD
 *   gcc -O2 -fPIC -shared -Wall -o netspeed.so netspeed.c
 */
#define _GNU_SOURCE
#include <fcntl.h>
#include <link.h>
#include <stdint.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

#define EXE_NAME "RSDragonwildsServer-Linux-Shipping"
#define FUNCTION "UWorld::NotifyControlMessage("     /* Unreal's handler for messages from joining players */

/*
 * The machine code we're looking for (x86-64). In C it would be:
 *     if (asked < max) max = asked;       <- the step we remove
 *     speed = max < 1800 ? 1800 : max;    <- unchanged
 */
static const unsigned char core[] = {
    0x39,0xc8,                           /* cmp    eax, ecx      asked vs. max         */
    0x0f,0x4c,0xc8,                      /* cmovl  ecx, eax      use asked if lower <- */
    0x81,0xf9,0x09,0x07,0x00,0x00,       /* cmp    ecx, 1801                           */
    0xba,0x08,0x07,0x00,0x00,            /* mov    edx, 1800                           */
    0x0f,0x4d,0xd1,                      /* cmovge edx, ecx      never below 1800      */
};
#define PATCH_AT 2                                          /* where the cmovl starts */
static const unsigned char nop3[3] = { 0x0f,0x1f,0x00 };    /* a 3-byte "do nothing" instruction */

/* Messages go to the server's normal log output (stderr). */
#define TAG "[netspeed-mod] "
#define SAY(s) do { if (write(2, TAG s "\n", sizeof(TAG s "\n") - 1) < 0) {} } while (0)
#define OFF(s) do { SAY("OFF: " s " Running normally."); return; } while (0)

/*
 * ---- Symbol file ----
 * The server ships with a .sym file that maps addresses to function names (Unreal uses it for crash
 * reports). We use it to confirm that the code we found is in the right function.
 * Layout: a 4-byte record count, then 20-byte records sorted by address, then the names as text.
 */
struct sym { const unsigned char *p; size_t size, names; uint32_t n; };

/* Address stored in record i. */
static uint64_t rec_addr(const struct sym *s, uint32_t i)
{
    uint64_t a; memcpy(&a, s->p + 4 + (size_t)i * 20, 8); return a;
}

/* Open the symbol file read-only. Returns 0 if it's missing or not in the format above. */
static int open_sym(struct sym *s, const char *path)
{
    struct stat st;
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return 0;
    if (fstat(fd, &st) || st.st_size < 64) { close(fd); return 0; }
    s->size = (size_t)st.st_size;
    s->p = mmap(0, s->size, PROT_READ, MAP_PRIVATE, fd, 0);
    close(fd);
    if (s->p == MAP_FAILED) return 0;
    memcpy(&s->n, s->p, 4);
    s->names = 4 + (size_t)s->n * 20;
    if (s->n < 2 || s->names >= s->size) return 0;
    for (uint32_t i = 1; i <= 200; i++)       /* spot-check that the records really are sorted */
        if (rec_addr(s, (uint64_t)(i - 1) * (s->n - 1) / 200) > rec_addr(s, (uint64_t)i * (s->n - 1) / 200)) return 0;
    return 1;
}

/* Is this address inside FUNCTION? Binary search for the last record at or before it. */
static int in_function(const struct sym *s, uint64_t addr)
{
    uint32_t lo = 0, hi = s->n, off;
    while (lo < hi) {
        uint32_t mid = lo + (hi - lo) / 2;
        if (rec_addr(s, mid) <= addr) lo = mid + 1; else hi = mid;
    }
    if (!lo) return 0;
    memcpy(&off, s->p + 4 + (size_t)(lo - 1) * 20 + 16, 4);   /* where this record's name starts */
    size_t at = s->names + off, len = sizeof FUNCTION - 1;
    return at + len < s->size && !memcmp(s->p + at, FUNCTION, len);
}

/*
 * ---- The running server ----
 * Where the server's code was loaded in memory.
 */
struct image { uintptr_t bias, base; struct { uintptr_t start, size; } code[8]; int n; };

/* Called by dl_iterate_phdr for each loaded file. We only want the first one: the server itself. */
static int look(struct dl_phdr_info *in, size_t size, void *arg)
{
    struct image *im = arg;
    (void)size;
    im->bias = in->dlpi_addr;
    im->base = UINTPTR_MAX;
    for (int i = 0; i < in->dlpi_phnum; i++) {
        const ElfW(Phdr) *p = &in->dlpi_phdr[i];
        if (p->p_type != PT_LOAD) continue;
        if (p->p_vaddr < im->base) im->base = p->p_vaddr;
        if ((p->p_flags & PF_X) && (p->p_flags & PF_R) && im->n < 8) {
            im->code[im->n].start = in->dlpi_addr + p->p_vaddr;
            im->code[im->n++].size = p->p_filesz;
        }
    }
    return 1;   /* stop after the first entry */
}

/* Runs once, before the server's own code starts. */
__attribute__((constructor)) static void start(void)
{
    /* LD_PRELOAD also applies to helper programs the service starts (like the Steam updater).
     * Leave those alone: only continue if this is the Dragonwilds server. */
    char path[4096 + 8];
    ssize_t len = readlink("/proc/self/exe", path, 4095);
    ssize_t want = sizeof EXE_NAME - 1;
    if (len <= want || path[len - want - 1] != '/' || memcmp(path + len - want, EXE_NAME, want)) return;
    memcpy(path + len, ".sym", 5);      /* the symbol file sits next to the server program */

    struct sym s;
    if (!open_sym(&s, path)) OFF("can't read the game's symbol file.");

    struct image im = { 0 };
    dl_iterate_phdr(look, &im);

    /* Search the server's code for the calculation. A match only counts if the instructions on
     * both sides are right too, and the symbol file says it's in the right function. */
    unsigned char *spot = 0;
    int count = 0;
    for (int i = 0; i < im.n; i++) {
        unsigned char *p = (unsigned char *)im.code[i].start, *end = p + im.code[i].size;
        unsigned char *first = p + 6;
        while (first < end && (p = memmem(first, end - first, core, sizeof core))) {
            first = p + 1;
            if (p + sizeof core + 3 > end) break;
            /* just before: mov ecx, [driver + MaxClientRate] */
            if (p[-6] != 0x8b || (p[-5] & 0xf8) != 0x88) continue;
            /* just after: mov [connection + speed], edx */
            if (p[sizeof core] != 0x89 || (p[sizeof core + 1] & 0xf8) != 0x50) continue;
            if (!in_function(&s, (uintptr_t)p - im.bias - im.base)) continue;
            spot = p;
            count++;
        }
    }
    munmap((void *)s.p, s.size);

    /* Only continue if there's exactly one match. */
    if (count == 0) OFF("the game's code has changed, so the mod needs an update.");
    if (count > 1) OFF("found more than one possible spot, so the mod needs an update.");

    /* Program code is normally read-only. Make that one page writable (two if the bytes cross into
     * the next one), change the 3 bytes, then make it read-only and executable again. */
    unsigned char *at = spot + PATCH_AT;
    uintptr_t page = (uintptr_t)sysconf(_SC_PAGESIZE);
    uintptr_t from = (uintptr_t)at & ~(page - 1), to = ((uintptr_t)at + 3 + page - 1) & ~(page - 1);
    if (mprotect((void *)from, to - from, PROT_READ | PROT_WRITE)) OFF("not allowed to change memory.");
    memcpy(at, nop3, 3);
    if (mprotect((void *)from, to - from, PROT_READ | PROT_EXEC)) {
        /* The server can't run code from this page now, so stop instead of crashing later. */
        SAY("ERROR: could not finish; stopping so the server can restart cleanly.");
        _exit(1);
    }
    __builtin___clear_cache((char *)at, (char *)at + 3);
    SAY("ON: every player gets the server's network speed.");
}
