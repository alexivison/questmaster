# Manifest listing cache

`Store.DiscoverSessions` (`internal/state/discovery.go`) lists the state root, stats each
manifest and decodes only a file that changed since the last call on that root.

- **One cache per state root, process-wide.** The daemon opens several `Store`s on one root;
  all share it. Each call holds the cache's lock for the whole listing, so concurrent callers
  never decode the same file twice.
- **A file is unchanged only if inode, size, mtime and ctime all match** (`fileStamp`,
  `filestamp_linux.go` and `filestamp_darwin.go`). Never mtime and size alone: a write can
  preserve the mtime on purpose (`preserveModTime`), but it renames a new file into place, so
  the inode and ctime change. A miss reads through one descriptor and stamps that descriptor,
  so the stamp is never newer than the content it guards.
- **Callers get clones.** `Manifest.Clone` (`manifest_clone.go`) shares no slice, map, pointer or
  raw-JSON byte with the cache. Adding a reference-typed field to `Manifest`, `AgentManifest` or
  `DisplayMetadata` means adding it to `Clone`; `TestManifestClone_CoversEveryReferenceField`
  fails until you do.
- **Entries for files no longer listed are dropped**, so the cache never holds more than the
  directory. A corrupt manifest is cached as corrupt and read again when its file changes. A
  missing root drops the root's cache.
- `Store.Read`, `Update` and every write path bypass the cache.
