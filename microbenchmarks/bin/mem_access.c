#define _GNU_SOURCE

#if defined(__x86_64__)
#include <emmintrin.h>
#endif
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <time.h>
#include <pthread.h>
#include <unistd.h>
#include <assert.h>
#include <sched.h>

#define GB (1024UL * 1024UL * 1024UL)  // 1 GB in bytes
#define MB (1024UL * 1024UL)           // 1 MB in bytes

#define CXL_DEVICE_PATH "/dev/dax1.0"

void non_temporal_write_ul(unsigned long *dst, unsigned long value) {
#if defined(__x86_64__)
    // Use _mm_stream_si64 for non-temporal store of 64-bit value
    _mm_stream_si64((long long int *)dst, (long long int)value);
#else
    // No non-temporal store in the base RISC-V ISA: plain store.
    *(volatile unsigned long *)dst = value;
#endif
}

// Timestamp counter. Its frequency is calibrated at runtime by
// est_cycles_per_sec(), so any monotonic counter works.
static inline unsigned long long rdtsc() {
#if defined(__x86_64__)
    unsigned int lo, hi;
    __asm__ __volatile__("rdtsc" : "=a"(lo), "=d"(hi));
    return ((unsigned long long)hi << 32) | lo;
#elif defined(__riscv)
    // `time` CSR; user-mode `rdcycle` is disabled by default on Linux >= 6.6.
    unsigned long long t;
    __asm__ __volatile__("rdtime %0" : "=r"(t));
    return t;
#else
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC_RAW, &ts);
    return (unsigned long long)ts.tv_sec * 1000000000ULL + ts.tv_nsec;
#endif
}

static inline uint64_t time_now_us() {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    uint64_t microseconds = ts.tv_sec * 1000000ULL + ts.tv_nsec / 1000;
    return microseconds;
}

uint64_t rand_u64() {
    uint64_t upper = (uint64_t)rand();
    uint64_t lower = (uint64_t)rand();
    return (upper << 32) | lower;
}

// Estimate the number of CPU cycles in one second
unsigned long long est_cycles_per_sec() {
    unsigned long long start = rdtsc();
    sleep(1);
    unsigned long long end = rdtsc();
    unsigned long long cycles_per_second = end - start;

    return cycles_per_second;
}

struct mem_access_args {
    char* memory;
    size_t size;
    size_t non_hot_freq;
    size_t interval_secs;
};

void* mem_access(void* _args) {
    struct mem_access_args* args = (struct mem_access_args *)_args;

    size_t hot_size_mb = 512;
    size_t hot_size = hot_size_mb * MB;  // Size of the hot subset
    size_t dram_size = 4 * GB;

    char* memory = args->memory;
    size_t size = args->size;
    size_t non_hot_freq = args->non_hot_freq;
    size_t interval_secs = args->interval_secs;

    // size_t current_hot_offset = 0;
    size_t current_hot_offset = dram_size;

    unsigned long long cycles_per_second = est_cycles_per_sec();
    // printf("cycles per second: %llu\n", cycles_per_second);
    printf("Changing hot set every %lu second(s) on average.\n", interval_secs);

    // Access different 1 GB subsets every second
    while (1) {
        size_t num_accesses = 0;

        double jiffy = 0.001;
        double n_jiffs = rand() % 500;

        double interval_actual = interval_secs + n_jiffs * jiffy;
        // double interval_actual = interval_secs;

        fprintf(stderr,
                "hotshift_ts %lu accessing hot set [%p, %p) for %.3fs (in "
                "%ldth GB, hot set "
                "%lu MB, non-hot every %lu-th access)\n",
                time_now_us(), &memory[current_hot_offset],
                &memory[current_hot_offset + hot_size], interval_actual,
                current_hot_offset / GB, hot_size_mb, non_hot_freq);

        // Access random offsets within the current hot 1 GB subset for ~1
        // second
        unsigned long long start_cycles = rdtsc();

        while (rdtsc() - start_cycles <
               (uint64_t)(cycles_per_second * interval_actual)) {
            if (non_hot_freq == 0 || rand() % non_hot_freq != 0) {
                // Hot set access
                size_t random_offset = rand_u64() % hot_size;
                memory[current_hot_offset + random_offset] ^= 1;
            } else {
                // Cold set access (could be anywhere)
                size_t random_offset;
                do {
                    random_offset = rand_u64() % size;
                } while (random_offset >= current_hot_offset &&
                         random_offset < (current_hot_offset + hot_size));
                memory[random_offset] ^= 1;
            }
            num_accesses++;
        }

        printf("Made %lu accesses\n", num_accesses);

        // Pick a random 1 GB subset within the allocated memory
        size_t next_hot_offset = 0;
        do {
            next_hot_offset = hot_size * (rand_u64() % (size / hot_size));
        } while (next_hot_offset == current_hot_offset);

        // next_hot_offset = current_hot_offset + GB;
        // if (next_hot_offset >= size) {
        //     next_hot_offset = 0;
        // }

        current_hot_offset = next_hot_offset;
    }

    return 0;
}

void *mmap_normal(size_t size) {
    // Allocate N GB of memory using mmap
    char *memory = (char *)mmap(NULL, size, PROT_READ | PROT_WRITE,
                                MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (memory == MAP_FAILED) {
        perror("mmap");
        exit(EXIT_FAILURE);
    }

    return memory;
}
void *mmap_cxl(size_t size) {
    // Open the device file
    int cxl_dax_dev = open(CXL_DEVICE_PATH, O_RDWR);
    if (cxl_dax_dev == -1) {
        perror("Error opening device file");
        exit(EXIT_FAILURE);
    }

    // Map the device memory into our address space
    void *cxl_mem =
        mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, cxl_dax_dev, 0);
    if (cxl_mem == MAP_FAILED) {
        perror("Error mapping device memory");
        close(cxl_dax_dev);
        exit(EXIT_FAILURE);
    }

    return cxl_mem;
}

int main(int argc, char *argv[]) {
    if (argc != 6) {
        printf("Expected 6 args, got %d args\n", argc);
        fprintf(stderr,
                "Usage: %s <N (number of GBs)> <K (every Kth access is "
                "non-hot)> <S (seconds before hotset change)> <NT (N threads)> [cxl/mmap]\n",
                argv[0]);
        return EXIT_FAILURE;
    }

    size_t N = (size_t)atoi(argv[1]);  // Number of GBs to allocate
    if (N == 0) {
        fprintf(stderr, "Error: N must be greater than 0.\n");
        return EXIT_FAILURE;
    }

    size_t K = (size_t)atoi(argv[2]);  // every k-th access is non-hot

    size_t S = (size_t)atoi(argv[3]);  // change hotset every S second.
    if (S == 0) {
        fprintf(stderr, "Error: S must be greater than 0.\n");
        return EXIT_FAILURE;
    }

    size_t NT = (size_t)atoi(argv[4]);
    if (NT == 0) {
        fprintf(stderr, "Error: NT must be greater than 0.\n");
        return EXIT_FAILURE;
    }

    int only_use_cxl = 0;
    if (argc == 6) {
        only_use_cxl = (int)atoi(argv[5]);
    }

    char *memory = 0;

    if (only_use_cxl) {
        memory = (char *)mmap_cxl(N * GB);
        printf("Allocated %zu GB of memory using mmap (CXL-only).\n", N);
    } else {
        memory = (char *)mmap_normal(N * GB);
        printf("Allocated %zu GB of memory using mmap.\n", N);
    }

    struct mem_access_args args;
    args.memory = memory;
    args.size = N * GB;
    args.non_hot_freq = K;
    args.interval_secs = S;

    size_t num_threads = NT;
    pthread_t threads[num_threads];
    printf("Spawning %lu threads...\n", num_threads);
    // Pin threads to CPUs first_cpu, first_cpu+1, ... (default 16, as on the
    // original x86 testbed). Override with MEM_ACCESS_FIRST_CPU; CPU ids wrap
    // around on machines with fewer CPUs (e.g. small RISC-V systems).
    size_t first_cpu = 16;
    const char *first_cpu_env = getenv("MEM_ACCESS_FIRST_CPU");
    if (first_cpu_env) first_cpu = (size_t)atoi(first_cpu_env);
    long ncpus = sysconf(_SC_NPROCESSORS_ONLN);
    if (ncpus < 1) ncpus = 1;
    for (size_t i = 0; i < num_threads; i++) {
        int rc = pthread_create(&threads[i], NULL, mem_access, &args);
        assert(!rc);

        cpu_set_t cpuset;
        CPU_ZERO(&cpuset);
        CPU_SET((first_cpu + i) % (size_t)ncpus, &cpuset);
        rc = pthread_setaffinity_np(threads[i], sizeof(cpu_set_t), &cpuset);
        if (rc != 0) {
            fprintf(stderr, "Error setting thread affinity: %s\n", strerror(rc));
            exit(-1);
        }
    }

    for (size_t i = 0; i < num_threads; i++) {
        pthread_join(threads[i], NULL);
    }

    // mem_access(memory, N * GB, K, S);

    // Unmap the allocated memory (unreachable code, but good practice)
    if (munmap(memory, N * GB) == -1) {
        perror("munmap");
    }

    return EXIT_SUCCESS;
}
