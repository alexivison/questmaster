package worktree

import (
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"path"
	"path/filepath"
	"slices"
	"strings"
)

// copyIncluded copies the files that patterns, the text of .worktreeinclude,
// selects from the main checkout into the new worktree. A file is copied when it
// matches a pattern, is ignored by git in the main checkout, and is ignored in
// the new worktree too, so a branch without the ignore rule does not receive a
// file its worker could commit. The last kind is named on log and skipped.
func copyIncluded(ctx context.Context, main, worktree, patterns string, log io.Writer) error {
	files, err := includedFiles(ctx, main, patterns)
	if err != nil || len(files) == 0 {
		return err
	}
	from, err := os.OpenRoot(main)
	if err != nil {
		return err
	}
	defer from.Close()
	to, err := os.OpenRoot(worktree)
	if err != nil {
		return err
	}
	defer to.Close()

	ignored, err := ignoredIn(ctx, worktree, to, files)
	if err != nil {
		return err
	}
	for _, name := range files {
		if err := context.Cause(ctx); err != nil {
			return err
		}
		if !ignored[name] {
			fmt.Fprintf(log, "questmaster: %s: skipped %q, which this branch does not ignore\n", includeFile, name)
			continue
		}
		// A checkout hook can have made the file already; the worktree's own stays.
		if err := copyEntry(from, to, name); err != nil && !errors.Is(err, os.ErrExist) {
			return err
		}
	}
	return nil
}

// ignoredIn returns the files the new worktree's checkout ignores. git refuses a
// path that runs through a symbolic link, so one is left out here: the branch
// put it there, and it could lead anywhere.
func ignoredIn(ctx context.Context, worktree string, root *os.Root, files []string) (map[string]bool, error) {
	real := map[string]bool{".": true} // directories that are missing or no symlink
	var realDir func(dir string) bool
	realDir = func(dir string) bool {
		ok, seen := real[dir]
		if !seen {
			ok = realDir(path.Dir(dir))
			if ok {
				info, err := root.Lstat(dir)
				ok = errors.Is(err, os.ErrNotExist) || (err == nil && info.IsDir())
			}
			real[dir] = ok
		}
		return ok
	}
	var ask []string
	for _, name := range files {
		if realDir(path.Dir(name)) {
			ask = append(ask, name)
		}
	}
	matched, err := checkIgnore(ctx, worktree, ask)
	if err != nil {
		return nil, err
	}
	ignored := make(map[string]bool, len(matched))
	for _, name := range matched {
		ignored[name] = true
	}
	return ignored, nil
}

// includedFiles lists the ignored files in the main checkout that patterns select,
// with the meaning Claude Code gives the file.
func includedFiles(ctx context.Context, main, patterns string) ([]string, error) {
	lines := strings.Split(strings.TrimPrefix(patterns, "\ufeff"), "\n")
	if !selects(lines) {
		return nil, nil
	}
	// --directory names a directory that is ignored as a whole (node_modules/)
	// once instead of listing its files.
	out, err := git(ctx, main, "ls-files", "-z", "--others", "--ignored", "--exclude-standard", "--directory")
	if err != nil {
		return nil, err
	}
	all := strings.Join(lines, "\n")
	candidates := map[string][]string{} // pattern text to the files to try it on
	dirs := map[string][]string{}       // pattern text to the directories it can reach into
	for _, entry := range splitNUL(out) {
		dir, isDir := strings.CutSuffix(entry, "/")
		if !isDir {
			candidates[all] = append(candidates[all], entry)
			continue
		}
		reaching := slices.DeleteFunc(slices.Clone(lines), func(line string) bool { return !reaches(line, dir) })
		if selects(reaching) {
			text := strings.Join(reaching, "\n")
			dirs[text] = append(dirs[text], entry)
		}
	}
	for text, entries := range dirs {
		for chunk := range slices.Chunk(entries, 1000) { // bounded by the argument size limit
			args := []string{"--literal-pathspecs", "ls-files", "-z", "--others", "--ignored", "--exclude-standard", "--"}
			out, err := git(ctx, main, append(args, chunk...)...)
			if err != nil {
				return nil, err
			}
			for _, entry := range splitNUL(out) {
				if !strings.HasSuffix(entry, "/") { // a nested repository
					candidates[text] = append(candidates[text], entry)
				}
			}
		}
	}

	var files []string
	for text, names := range candidates {
		matched, err := matchPatterns(ctx, text, names)
		if err != nil {
			return nil, err
		}
		files = append(files, matched...)
	}
	slices.Sort(files)
	return slices.Compact(files), nil
}

// selects reports whether any line is a pattern that can add a file.
func selects(lines []string) bool {
	return slices.ContainsFunc(lines, func(line string) bool {
		line = strings.TrimRight(line, " \t\r")
		return line != "" && line[0] != '#' && line[0] != '!'
	})
}

// reaches reports whether a pattern line applies inside dir, a directory git
// ignores as a whole. One that floats (**/x, or x, which git reads the same way)
// applies only when its first name is in dir's own path: **/config.json does not
// pick files out of node_modules, vendor/**/config.json does out of vendor. It
// may say yes too often; git then settles each file.
func reaches(line, dir string) bool {
	pattern := strings.TrimRight(line, " \t\r")
	if pattern == "" || pattern[0] == '#' || pattern[0] == '!' {
		return true // a negation only takes files away
	}
	pattern = strings.TrimSuffix(pattern, "/")
	floats := !strings.Contains(pattern, "/")
	want := strings.Split(strings.TrimPrefix(pattern, "/"), "/")
	have := strings.Split(dir, "/")
	for len(want) > 0 && want[0] == "**" {
		floats, want = true, want[1:]
	}
	if len(want) == 0 {
		return true
	}
	if floats {
		return slices.ContainsFunc(have, func(name string) bool { return segmentMatches(want[0], name) })
	}
	for i := range min(len(want), len(have)) {
		if want[i] == "**" {
			return true
		}
		if !segmentMatches(want[i], have[i]) {
			return false
		}
	}
	return true
}

func segmentMatches(pattern, name string) bool {
	pattern = strings.ReplaceAll(pattern, "[!", "[^")
	ok, err := path.Match(strings.ToLower(pattern), strings.ToLower(name))
	return ok || err != nil
}

// matchPatterns returns the names that the pattern text matches. git does the
// matching, in an empty scratch repository where no other ignore rule applies.
func matchPatterns(ctx context.Context, text string, names []string) ([]string, error) {
	scratch, err := os.MkdirTemp("", "questmaster-worktreeinclude-")
	if err != nil {
		return nil, err
	}
	defer os.RemoveAll(scratch)
	repo, patterns := filepath.Join(scratch, "repo"), filepath.Join(scratch, "patterns")
	if err := os.WriteFile(patterns, []byte(text), 0o600); err != nil {
		return nil, err
	}
	if _, err := git(ctx, scratch, "init", "--quiet", "--template=", repo); err != nil {
		return nil, err
	}
	return checkIgnore(ctx, repo, names, "-c", "core.excludesFile="+patterns)
}

// checkIgnore returns the names git ignores in the checkout at dir. A tracked
// file is not ignored.
func checkIgnore(ctx context.Context, dir string, names []string, config ...string) ([]string, error) {
	if len(names) == 0 {
		return nil, nil
	}
	// "./" keeps a name that starts with a colon from being read as pathspec magic.
	var stdin strings.Builder
	for _, name := range names {
		stdin.WriteString("./" + name + "\x00")
	}
	out, err := gitInput(ctx, dir, stdin.String(), append(config, "check-ignore", "-z", "--stdin")...)
	if err != nil && exitCode(err) != 1 { // 1: none is ignored
		return nil, err
	}
	matched := splitNUL(out)
	for i, name := range matched {
		matched[i] = strings.TrimPrefix(name, "./")
	}
	return matched, nil
}

// copyEntry copies one file. Both ends go through an os.Root, so no symbolic link
// can lead the copy out of either checkout; a link is copied as a link.
func copyEntry(from, to *os.Root, name string) error {
	info, err := from.Lstat(name)
	if errors.Is(err, os.ErrNotExist) {
		return nil // removed since it was listed
	}
	if err != nil {
		return err
	}
	dir := path.Dir(name)
	switch {
	case info.Mode()&os.ModeSymlink != 0:
		target, err := from.Readlink(name)
		if err != nil {
			return err
		}
		if err := to.MkdirAll(dir, 0o755); err != nil {
			return err
		}
		return to.Symlink(target, name)
	case !info.Mode().IsRegular():
		return nil // a socket or pipe
	}
	src, err := from.Open(name)
	if err != nil {
		return err
	}
	defer src.Close()
	if err := to.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	if cloned, err := cloneFile(src, to, dir, path.Base(name)); cloned || err != nil {
		return err
	}
	dst, err := to.OpenFile(name, os.O_WRONLY|os.O_CREATE|os.O_EXCL, info.Mode().Perm())
	if err != nil {
		return err
	}
	// On Linux io.Copy shares the blocks where the filesystem can.
	_, err = io.Copy(dst, src)
	return errors.Join(err, dst.Close())
}
