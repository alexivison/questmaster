//go:build linux || darwin

package state

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"time"
)

type Quest struct {
	Attachments []QuestAttachment `json:"attachments,omitempty"`
	ID          string            `json:"id"`
	Content     string            `json:"content"`
	Types       []string          `json:"types,omitempty"`
	Size        string            `json:"size,omitempty"`
	// PullRequests are the quest's PRs as `pr watch` keys (host/owner/repo#n), set by hand.
	PullRequests []string `json:"pull_requests,omitempty"`
	ProjectID    string   `json:"project_id,omitempty"`
	ProjectPath  string   `json:"project_path,omitempty"`
	ProjectName  string   `json:"project_name,omitempty"`
	CreatedAt    string   `json:"created_at,omitempty"`
	UpdatedAt    string   `json:"updated_at,omitempty"`
	SessionID    string   `json:"session_id,omitempty"`
}

var questTypeOrder = []string{"bug", "improvement", "feature", "research", "decision", "cleanup"}

var questSizeOrder = []string{"S", "M", "L"}

// NormalizeQuestTags validates and canonicalizes the fixed quest tag groups.
func NormalizeQuestTags(types []string, size string) ([]string, string, error) {
	normalizedTypes, err := NormalizeQuestTypes(types)
	if err != nil {
		return nil, "", err
	}
	normalizedSize, err := NormalizeQuestSize(size)
	if err != nil {
		return nil, "", err
	}
	return normalizedTypes, normalizedSize, nil
}

// NormalizeQuestTypes validates type tags and returns them in the fixed display order.
func NormalizeQuestTypes(types []string) ([]string, error) {
	allowed := make(map[string]struct{}, len(questTypeOrder))
	selected := make(map[string]struct{}, len(types))
	for _, value := range questTypeOrder {
		allowed[value] = struct{}{}
	}
	for _, raw := range types {
		value := strings.ToLower(strings.TrimSpace(raw))
		if _, ok := allowed[value]; !ok {
			return nil, fmt.Errorf("invalid quest type %q (valid types: %s)", raw, strings.Join(questTypeOrder, ", "))
		}
		if _, duplicate := selected[value]; duplicate {
			return nil, fmt.Errorf("duplicate quest type %q", raw)
		}
		selected[value] = struct{}{}
	}

	normalized := make([]string, 0, len(selected))
	for _, value := range questTypeOrder {
		if _, ok := selected[value]; ok {
			normalized = append(normalized, value)
		}
	}
	return normalized, nil
}

// NormalizeQuestSizes validates size filters and returns canonical size values in fixed order.
func NormalizeQuestSizes(sizes []string) ([]string, error) {
	selected := make(map[string]struct{}, len(sizes))
	for _, raw := range sizes {
		size, err := NormalizeQuestSize(raw)
		if err != nil {
			return nil, err
		}
		if size == "" {
			return nil, fmt.Errorf("invalid quest size %q (valid sizes: %s)", raw, strings.Join(questSizeOrder, ", "))
		}
		if _, duplicate := selected[size]; duplicate {
			return nil, fmt.Errorf("duplicate quest size %q", raw)
		}
		selected[size] = struct{}{}
	}

	normalized := make([]string, 0, len(selected))
	for _, value := range questSizeOrder {
		if _, ok := selected[value]; ok {
			normalized = append(normalized, value)
		}
	}
	return normalized, nil
}

// NormalizeQuestSize validates one optional size tag and returns its uppercase form.
func NormalizeQuestSize(size string) (string, error) {
	size = strings.ToUpper(strings.TrimSpace(size))
	if size == "" {
		return "", nil
	}
	for _, value := range questSizeOrder {
		if size == value {
			return size, nil
		}
	}
	return "", fmt.Errorf("invalid quest size %q (valid sizes: %s)", size, strings.Join(questSizeOrder, ", "))
}

var pullRequestKeyRef = regexp.MustCompile(`^([^/\s]+)/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)#([0-9]+)$`)

// NormalizeQuestPullRequests turns PR refs into the key `pr watch` uses (host/owner/repo#n, lowercase),
// dropping repeats and keeping the order of first appearance. It takes what ParsePullRequestRef takes,
// or a key it returned earlier, so a stored list passes through unchanged.
func NormalizeQuestPullRequests(refs []string) ([]string, error) {
	var keys []string
	seen := make(map[string]struct{}, len(refs))
	for _, raw := range refs {
		raw = strings.TrimSpace(raw)
		if m := pullRequestKeyRef.FindStringSubmatch(raw); m != nil {
			raw = fmt.Sprintf("https://%s/%s/%s/pull/%s", m[1], m[2], m[3], m[4])
		}
		ref, err := ParsePullRequestRef(raw)
		if err != nil {
			return nil, err
		}
		if _, dup := seen[ref.Key]; dup {
			continue
		}
		seen[ref.Key] = struct{}{}
		keys = append(keys, ref.Key)
	}
	return keys, nil
}

// ResolveQuestProject gives a quest's project for a path, the way `quest add --project` does: "~" and a
// leading "~/" expand to the home directory, the path is made absolute, and the project resolver under
// stateRoot supplies the id and name. When strict, the path must be an existing directory inside a
// project; otherwise anything else gives an empty project.
func ResolveQuestProject(stateRoot, path string, strict bool) (id, absPath, name string, err error) {
	path = strings.TrimSpace(path)
	if path == "" {
		return "", "", "", nil
	}
	abs, err := filepath.Abs(ExpandHome(path))
	if err != nil {
		return "", "", "", err
	}
	if strict {
		if info, err := os.Stat(abs); err != nil || !info.IsDir() {
			return "", "", "", fmt.Errorf("project path is not a directory: %s", path)
		}
	}
	reg, err := NewProjectStore(stateRoot).Load()
	if err != nil {
		return "", "", "", err
	}
	project, ok := NewProjectResolver().Resolve(reg, abs)
	if !ok {
		if strict {
			return "", "", "", fmt.Errorf("project path is not in a git repo or an added project folder: %s", path)
		}
		return "", "", "", nil
	}
	return project.ID, filepath.Clean(abs), project.Name, nil
}

// ExpandHome expands "~" and a leading "~/" to the home directory. Other paths, "~user" included, are
// returned as given.
func ExpandHome(path string) string {
	if path != "~" && !strings.HasPrefix(path, "~/") {
		return path
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return path
	}
	return filepath.Join(home, path[1:])
}

type questRegistry struct {
	Quests []Quest `json:"quests,omitempty"`
}

func QuestsRegistryPath(root string) string {
	return filepath.Join(root, "quests.json")
}

func QuestsRegistryLockPath(root string) string {
	return filepath.Join(root, "quests.json.lock")
}

func LoadQuestsAt(root string) ([]Quest, error) {
	if root == "" {
		return nil, nil
	}
	if _, err := os.Stat(root); err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return nil, nil
		}
		return nil, err
	}
	var quests []Quest
	err := withQuestsRegistryLock(root, func() error {
		var err error
		quests, err = loadQuestsLocked(root)
		return err
	})
	return quests, err
}

func UpsertQuestAt(root string, quest Quest) (Quest, error) {
	return SaveQuestWithAttachmentsAt(root, quest, nil, nil)
}

// SaveQuestWithAttachmentsAt saves a quest and applies attachment changes atomically.
// Existing attachments are read under the registry lock, not taken from the caller.
func SaveQuestWithAttachmentsAt(root string, quest Quest, paths, detachIDs []string) (Quest, error) {
	if root == "" {
		return Quest{}, errors.New("no state root resolved")
	}
	quest.Content = strings.TrimSpace(quest.Content)
	if quest.Content == "" {
		return Quest{}, errors.New("quest content is required")
	}
	if quest.SessionID != "" && !IsValidSessionID(quest.SessionID) {
		return Quest{}, fmt.Errorf("invalid session id: %q", quest.SessionID)
	}
	normalizedTypes, normalizedSize, err := NormalizeQuestTags(quest.Types, quest.Size)
	if err != nil {
		return Quest{}, err
	}
	quest.Types, quest.Size = normalizedTypes, normalizedSize
	if quest.PullRequests, err = NormalizeQuestPullRequests(quest.PullRequests); err != nil {
		return Quest{}, err
	}
	quest = normalizeQuest(quest)

	var saved Quest
	err = withQuestsRegistryLock(root, func() (err error) {
		quests, err := loadQuestsLocked(root)
		if err != nil {
			return err
		}
		var previous []QuestAttachment
		for _, existing := range quests {
			if existing.ID == quest.ID {
				previous = existing.Attachments
				break
			}
		}
		attachments, created, removed, err := prepareQuestAttachments(root, previous, paths, detachIDs)
		if err != nil {
			return err
		}
		defer func() {
			if err != nil {
				removeQuestAttachmentFiles(root, created)
			} else {
				removeQuestAttachmentFiles(root, removed)
			}
		}()
		quest.Attachments = attachments
		now := time.Now().UTC().Format(time.RFC3339Nano)
		if quest.ID == "" {
			quest.ID = nextQuestID(quests, time.Now())
		}
		for i := range quests {
			if quests[i].ID == quest.ID {
				if quest.CreatedAt == "" {
					quest.CreatedAt = quests[i].CreatedAt
				}
				quest.UpdatedAt = now
				saved = quest
				quests[i] = quest
				return writeQuestsLocked(root, quests)
			}
		}
		if quest.CreatedAt == "" {
			quest.CreatedAt = now
		}
		if quest.UpdatedAt == "" {
			quest.UpdatedAt = now
		}
		saved = quest
		return writeQuestsLocked(root, append(quests, quest))
	})
	return saved, err
}

func RemoveQuestAt(root, id string) (bool, error) {
	id = strings.TrimSpace(id)
	if id == "" {
		return false, errors.New("quest id is required")
	}
	if root == "" {
		return false, errors.New("no state root resolved")
	}
	removed := false
	err := withQuestsRegistryLock(root, func() error {
		quests, err := loadQuestsLocked(root)
		if err != nil {
			return err
		}
		var attachments []QuestAttachment
		next := make([]Quest, 0, len(quests))
		for _, quest := range quests {
			if quest.ID == id {
				attachments = quest.Attachments
				removed = true
				continue
			}
			next = append(next, quest)
		}
		if !removed {
			return nil
		}
		if err := writeQuestsLocked(root, next); err != nil {
			return err
		}
		removeQuestAttachmentFiles(root, attachments)
		return nil
	})
	return removed, err
}

func FilterQuests(quests []Quest, projectID, query string, typeFilters, sizeFilters []string) []Quest {
	projectID = strings.TrimSpace(projectID)
	query = strings.ToLower(strings.TrimSpace(query))
	typeSet := make(map[string]struct{}, len(typeFilters))
	for _, value := range typeFilters {
		typeSet[value] = struct{}{}
	}
	sizeSet := make(map[string]struct{}, len(sizeFilters))
	for _, value := range sizeFilters {
		sizeSet[value] = struct{}{}
	}
	filtered := make([]Quest, 0, len(quests))
	for _, quest := range quests {
		if projectID != "" && quest.ProjectID != projectID {
			continue
		}
		if query != "" && !strings.Contains(strings.ToLower(quest.Content), query) {
			continue
		}
		if len(typeSet) > 0 {
			matchesType := false
			for _, value := range quest.Types {
				if _, ok := typeSet[value]; ok {
					matchesType = true
					break
				}
			}
			if !matchesType {
				continue
			}
		}
		if len(sizeSet) > 0 {
			if _, ok := sizeSet[quest.Size]; !ok {
				continue
			}
		}
		filtered = append(filtered, quest)
	}
	return SortedQuests(filtered)
}

func SortedQuests(quests []Quest) []Quest {
	if len(quests) == 0 {
		return nil
	}
	out := make([]Quest, 0, len(quests))
	for _, quest := range quests {
		quest = normalizeQuest(quest)
		if quest.ID == "" || quest.Content == "" {
			continue
		}
		out = append(out, quest)
	}
	sort.SliceStable(out, func(i, j int) bool {
		left, leftOK := parseQuestTime(out[i].UpdatedAt)
		right, rightOK := parseQuestTime(out[j].UpdatedAt)
		if leftOK && rightOK && !left.Equal(right) {
			return left.After(right)
		}
		if out[i].UpdatedAt != out[j].UpdatedAt {
			return out[i].UpdatedAt > out[j].UpdatedAt
		}
		return out[i].ID < out[j].ID
	})
	return out
}

func loadQuestsLocked(root string) ([]Quest, error) {
	data, err := os.ReadFile(QuestsRegistryPath(root))
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return nil, nil
		}
		return nil, err
	}
	var payload questRegistry
	if err := json.Unmarshal(data, &payload); err != nil {
		return nil, fmt.Errorf("decode quests registry: %w", err)
	}
	for i := range payload.Quests {
		quest := &payload.Quests[i]
		var err error
		quest.Types, quest.Size, err = NormalizeQuestTags(quest.Types, quest.Size)
		if err != nil {
			return nil, fmt.Errorf("quest %q: %w", quest.ID, err)
		}
	}
	return SortedQuests(payload.Quests), nil
}

func writeQuestsLocked(root string, quests []Quest) error {
	data, err := json.Marshal(questRegistry{Quests: SortedQuests(quests)})
	if err != nil {
		return fmt.Errorf("marshal quests registry: %w", err)
	}
	data = append(data, '\n')
	path := QuestsRegistryPath(root)
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, data, 0o644); err != nil {
		return fmt.Errorf("write tmp quests registry: %w", err)
	}
	if err := os.Rename(tmp, path); err != nil {
		os.Remove(tmp)
		return fmt.Errorf("rename quests registry: %w", err)
	}
	return nil
}

func withQuestsRegistryLock(root string, fn func() error) error {
	if err := EnsurePrivateStateRoot(root); err != nil {
		return fmt.Errorf("create state root: %w", err)
	}
	return withFileLock(QuestsRegistryLockPath(root), fn)
}

func nextQuestID(quests []Quest, now time.Time) string {
	if now.IsZero() {
		now = time.Now()
	}
	base := fmt.Sprintf("qst-%d", now.Unix())
	used := make(map[string]struct{}, len(quests))
	for _, quest := range quests {
		used[quest.ID] = struct{}{}
	}
	if _, ok := used[base]; !ok {
		return base
	}
	for i := 2; ; i++ {
		id := fmt.Sprintf("%s-%d", base, i)
		if _, ok := used[id]; !ok {
			return id
		}
	}
}

func normalizeQuest(quest Quest) Quest {
	quest.ID = strings.TrimSpace(quest.ID)
	quest.Content = strings.TrimSpace(quest.Content)
	quest.ProjectID = strings.TrimSpace(quest.ProjectID)
	quest.ProjectPath = strings.TrimSpace(quest.ProjectPath)
	if quest.ProjectPath != "" {
		quest.ProjectPath = filepath.Clean(quest.ProjectPath)
	}
	quest.ProjectName = strings.TrimSpace(quest.ProjectName)
	quest.SessionID = strings.TrimSpace(quest.SessionID)
	return quest
}

func parseQuestTime(raw string) (time.Time, bool) {
	t, err := time.Parse(time.RFC3339Nano, raw)
	return t, err == nil
}
