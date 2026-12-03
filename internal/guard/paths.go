package guard

import (
	"os"
	"path"
	"path/filepath"
	"strings"
	"sync"
)

// Env is what the checker knows about the machine and the worker it checks.
// Every path in it is absolute. Zone, TempDirs and the protected paths are
// resolved through symlinks, on first use, because only a delete needs them.
type Env struct {
	// Home is the user's home directory.
	Home string
	// StateRoot is the Questmaster state root.
	StateRoot string
	// Zone is the worker's worktree: the directory a delete may reach into. It
	// is empty when unknown, which leaves only the temp directories.
	Zone string
	// TempDirs are the temp directories a delete may reach into, inside but
	// not the directory itself. Production uses DefaultTempDirs.
	TempDirs []string
	// Environ reads a process environment variable.
	Environ func(string) string
	// Rules says which rules are on.
	Rules Rules

	once      sync.Once
	zone      string
	temps     []string
	protected []string
}

// DefaultTempDirs are the temp directories of this machine: the usual system
// ones, the platform's os.TempDir and the TMPDIR the environment names.
func DefaultTempDirs(environ func(string) string) []string {
	dirs := []string{"/tmp", "/var/tmp", "/private/tmp", "/private/var/tmp", os.TempDir()}
	if dir := environ("TMPDIR"); dir != "" {
		dirs = append(dirs, dir)
	}
	return dirs
}

func (e *Env) environ(name string) string {
	if e.Environ == nil {
		return os.Getenv(name)
	}
	return e.Environ(name)
}

// resolve fills the symlink-resolved path sets once.
func (e *Env) resolve() { e.once.Do(e.fill) }

func (e *Env) fill() {
	if e.Zone != "" {
		e.zone = realPath(e.Zone)
	}
	e.temps = realPaths(e.TempDirs)
	prot := []string{e.StateRoot}
	if e.Home != "" {
		for _, dir := range []string{".claude", ".codex", ".pi"} {
			prot = append(prot, filepath.Join(e.Home, dir))
		}
	}
	for _, name := range []string{"CLAUDE_CONFIG_DIR", "CODEX_HOME", "PI_HOME", "PI_CODING_AGENT_DIR"} {
		if dir := e.environ(name); dir != "" && filepath.IsAbs(dir) {
			prot = append(prot, dir)
		}
	}
	e.protected = realPaths(prot)
}

func realPaths(in []string) []string {
	var out []string
	seen := map[string]bool{}
	for _, p := range in {
		if p == "" || !filepath.IsAbs(p) {
			continue
		}
		r := realPath(p)
		if !seen[r] {
			seen[r] = true
			out = append(out, r)
		}
	}
	return out
}

// systemTrees are never deleted from, whatever the worker's worktree is.
// systemDirs are the directories that hold users' and volumes' trees: they
// are protected themselves, but a worktree may sit inside them.
var (
	systemTrees = []string{
		"/bin", "/sbin", "/usr", "/etc", "/lib", "/lib64", "/boot", "/dev", "/proc", "/sys",
		"/System", "/Library", "/Applications", "/opt", "/private/etc", "/var/db", "/var/lib", "/var/log",
		"/private/var/db", "/private/var/log",
	}
	systemDirs = []string{
		"/home", "/Users", "/Volumes", "/mnt", "/srv", "/root", "/cores", "/nix", "/var", "/private", "/private/var",
	}
)

// keptRoot says which directory of the home directory and of agent
// configuration and state p is, or is inside, and why it is kept. Nothing in
// it may be deleted, and nothing may be moved out of it. root is "" when p is
// elsewhere.
func (e *Env) keptRoot(p string) (root, why string) {
	e.resolve()
	if e.Home != "" {
		if home := realPath(e.Home); p == home {
			return home, "the home directory"
		}
	}
	for _, dir := range e.protected {
		if withinOrEqual(p, dir) {
			if e.StateRoot != "" && dir == realPath(e.StateRoot) {
				return dir, "the Questmaster state root"
			}
			return dir, "agent configuration (" + dir + ")"
		}
	}
	return "", ""
}

func (e *Env) keptReason(p string) string {
	_, why := e.keptRoot(p)
	return why
}

// protectedReason says why p may never be deleted by a recursive command, or "".
func (e *Env) protectedReason(p string) string {
	if why := e.keptReason(p); why != "" {
		return why
	}
	if e.Home != "" && within(realPath(e.Home), p) {
		return "a parent of the home directory"
	}
	for _, dir := range e.protected {
		if within(dir, p) {
			return "a parent of protected state (" + dir + ")"
		}
	}
	if p == "/" {
		return "the filesystem root"
	}
	for _, dir := range systemTrees {
		if withinOrEqual(p, dir) {
			return "a system path"
		}
	}
	for _, dir := range systemDirs {
		if p == dir {
			return "a system path"
		}
	}
	return ""
}

// inZone reports whether p is the worker's worktree or inside it.
func (e *Env) inZone(p string) bool {
	e.resolve()
	return e.zone != "" && withinOrEqual(p, e.zone)
}

// inTemp reports whether p is inside a temp directory. The directory itself
// does not count.
func (e *Env) inTemp(p string) bool {
	e.resolve()
	for _, dir := range e.temps {
		if within(p, dir) {
			return true
		}
	}
	return false
}

// within reports whether p is strictly inside dir.
func within(p, dir string) bool {
	if dir == "/" {
		return p != "/"
	}
	return strings.HasPrefix(p, dir+"/")
}

func withinOrEqual(p, dir string) bool { return p == dir || within(p, dir) }

// splitPath splits an absolute or relative path into its components.
func splitPath(p string) []string {
	var out []string
	for _, c := range strings.Split(p, "/") {
		if c != "" {
			out = append(out, c)
		}
	}
	return out
}

// realPath resolves p, an absolute path that may not exist, through symlinks
// and "..". A component that does not exist is kept as written.
func realPath(p string) string {
	if !filepath.IsAbs(p) {
		return filepath.Clean(p)
	}
	var out []string
	rest := splitPath(p)
	links := 0
	for len(rest) > 0 {
		c := rest[0]
		rest = rest[1:]
		switch c {
		case ".":
			continue
		case "..":
			if len(out) > 0 {
				out = out[:len(out)-1]
			}
			continue
		}
		cand := "/" + strings.Join(append(out[:len(out):len(out)], c), "/")
		if info, err := os.Lstat(cand); err == nil && info.Mode()&os.ModeSymlink != 0 {
			if links++; links > 40 {
				return filepath.Clean(p)
			}
			target, err := os.Readlink(cand)
			if err == nil {
				if filepath.IsAbs(target) {
					out = out[:0]
				}
				rest = append(splitPath(target), rest...)
				continue
			}
		}
		out = append(out, c)
	}
	return "/" + strings.Join(out, "/")
}

// absPath makes p absolute against dir and resolves it. ok is false for a
// relative path with no known directory.
func absPath(p, dir string, dirKnown bool) (string, bool) {
	if filepath.IsAbs(p) {
		return realPath(p), true
	}
	if !dirKnown || dir == "" {
		return "", false
	}
	return realPath(filepath.Join(dir, p)), true
}

// findWorktree returns the root of the checkout that holds dir: the nearest
// parent with a .git entry. A root that is the home directory or above it
// does not count, since a stray ~/.git would turn the whole home into a
// worktree.
func findWorktree(dir, home string) string {
	if dir == "" {
		return ""
	}
	dir = realPath(dir)
	realHome := ""
	if home != "" {
		realHome = realPath(home)
	}
	for cur := dir; ; {
		if _, err := os.Lstat(filepath.Join(cur, ".git")); err == nil {
			if realHome != "" && (cur == realHome || within(realHome, cur)) {
				return dir
			}
			if cur == "/" {
				return dir
			}
			return cur
		}
		parent := filepath.Dir(cur)
		if parent == cur {
			return dir
		}
		cur = parent
	}
}

// Secret paths: .env, .env.*, and anything under a secrets directory.

// envTemplateSuffixes end the name of a committed template, which holds
// placeholders and no secrets: .env.example, .env.local.example and so on.
var envTemplateSuffixes = []string{".example", ".sample", ".template", ".dist"}

func isEnvName(base string) bool {
	b := strings.ToLower(base)
	if b != ".env" && !strings.HasPrefix(b, ".env.") {
		return false
	}
	for _, s := range envTemplateSuffixes {
		if strings.HasSuffix(b, s) {
			return false
		}
	}
	return true
}

func isSecretsName(c string) bool { return strings.EqualFold(c, "secrets") }

// secretPath reports whether p names a file that holds secrets. A glob pattern
// counts when it could expand to one. dotMatch says the pattern's * and ? also
// match a leading dot, as in a Grep tool's glob; a shell glob does not.
func secretPath(p string, glob, dotMatch bool) bool {
	comps := splitPath(p)
	for i, c := range comps {
		last := i == len(comps)-1
		if !strings.ContainsAny(c, "*?[") {
			if isSecretsName(c) || (last && isEnvName(c)) {
				return true
			}
			continue
		}
		if !glob {
			continue
		}
		if globCouldMatch(c, "secrets", true, dotMatch) {
			return true
		}
		if last && (globCouldMatch(c, ".env", false, dotMatch) || globCouldMatch(c, ".env.local", false, dotMatch)) {
			return true
		}
	}
	return false
}

// globCouldMatch reports whether pattern could match name. A pattern with
// fewer than two literal characters is too loose to count against a plain
// name when needLiterals is set. A shell pattern that starts with a wildcard
// never matches a dotfile.
func globCouldMatch(pattern, name string, needLiterals, dotMatch bool) bool {
	if needLiterals {
		literals := 0
		for i := 0; i < len(pattern); i++ {
			if !strings.ContainsRune("*?[]", rune(pattern[i])) {
				literals++
			}
		}
		if literals < 2 {
			return false
		}
	}
	if !dotMatch && strings.HasPrefix(name, ".") && !strings.HasPrefix(pattern, ".") {
		return false
	}
	ok, err := path.Match(strings.ToLower(pattern), strings.ToLower(name))
	return err == nil && ok
}
