# cat.exe

The fastest, smallest, most efficient, cat.exe on windows ever made likely

Pros:

- zero heap
- less than 4 KB

### Alternatives
<https://github.com/uutils/coreutils> 
Can be considered as windows alternative but their cat.exe is 1MB big which is about 256x bigger.
We should embrace the art of simplicity.

### Is it memory safe?

Technically, it's not memory unsafe. Human provenance.

#### Linux support soon?

No linux already got the good parts years ago, there is no point of providing this shi on linux.

Flags support maybe later

### Build from source

We build with the 'release small' flag because 'fast' is not really necessary, as all the work involves I/O under the hood anyway.

```bash
zig build-exe cat.zig -OReleaseSmall -fstrip -fno-unwind-tables
```

_(zig 0.17.0 or higher)_
