package domain

import (
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"
)

type PromptExportResult struct {
	PromptCount int      `json:"promptCount"`
	FolderCount int      `json:"folderCount"`
	Files       []string `json:"files"`
}

var windowsReservedNames = map[string]bool{
	"CON": true, "PRN": true, "AUX": true, "NUL": true,
	"COM1": true, "COM2": true, "COM3": true, "COM4": true, "COM5": true,
	"COM6": true, "COM7": true, "COM8": true, "COM9": true,
	"LPT1": true, "LPT2": true, "LPT3": true, "LPT4": true, "LPT5": true,
	"LPT6": true, "LPT7": true, "LPT8": true, "LPT9": true,
}

// PromptExporter writes one readable Markdown file per live prompt, mirroring
// the app's folder hierarchy. Version history stays in SQLite and is not
// exported.
var PromptExporter = promptExporter{}

type promptExporter struct{}

func (promptExporter) Export(folders []Folder, prompts []Prompt, destination string) (PromptExportResult, error) {
	if err := os.MkdirAll(destination, 0o755); err != nil {
		return PromptExportResult{}, err
	}

	paths := folderExportPaths(folders)
	seenDirs := map[string]bool{}
	for _, path := range paths {
		if seenDirs[path] {
			continue
		}
		seenDirs[path] = true
		target := destination
		for _, component := range strings.Split(path, "/") {
			if component == "" {
				continue
			}
			target = filepath.Join(target, component)
		}
		if err := os.MkdirAll(target, 0o755); err != nil {
			return PromptExportResult{}, err
		}
	}

	usedPaths := map[string]bool{}
	files := []string{}
	live := make([]Prompt, 0, len(prompts))
	for _, prompt := range prompts {
		if prompt.DeletedAt == nil {
			live = append(live, prompt)
		}
	}
	sort.SliceStable(live, func(i, j int) bool { return live[i].ID < live[j].ID })

	for _, prompt := range live {
		relativeDirectory := ""
		if prompt.FolderID != nil {
			relativeDirectory = paths[*prompt.FolderID]
		}
		directory := destination
		if relativeDirectory != "" {
			for _, component := range strings.Split(relativeDirectory, "/") {
				if component == "" {
					continue
				}
				directory = filepath.Join(directory, component)
			}
		}
		filename := uniqueExportFilename(prompt, relativeDirectory, usedPaths)
		url := filepath.Join(directory, filename)
		content := markdownForPrompt(prompt, relativeDirectory)
		if err := os.WriteFile(url, []byte(content), 0o644); err != nil {
			return PromptExportResult{}, err
		}
		files = append(files, url)
	}

	return PromptExportResult{PromptCount: len(files), FolderCount: len(paths), Files: files}, nil
}

func markdownForPrompt(prompt Prompt, folderPath string) string {
	tags := make([]string, 0)
	for _, tag := range TagList(prompt.Tags) {
		tags = append(tags, yamlString(tag))
	}
	updated := time.Unix(int64(prompt.UpdatedAt), 0).UTC()
	// Keep the fractional part like the macOS ISO8601 formatter does when the
	// Date contains sub-second precision: withInternetDateTime drops it, so
	// truncating is correct here.
	lines := []string{
		"---",
		fmt.Sprintf("id: %d", prompt.ID),
		"title: " + yamlString(prompt.Title),
		"folder: " + yamlString(folderPath),
		"tags: [" + strings.Join(tags, ", ") + "]",
		"summary: " + yamlString(prompt.Summary),
		"author: " + yamlString(prompt.Author),
		fmt.Sprintf("version: %d", prompt.Version),
		"updated: " + updated.Format(time.RFC3339),
		"---",
		"",
	}
	body := prompt.Body
	content := strings.Join(lines, "\n") + "\n" + body
	if !strings.HasSuffix(body, "\n") {
		content += "\n"
	}
	return content
}

func yamlString(value string) string {
	replacer := strings.NewReplacer(
		"\\", "\\\\",
		"\"", "\\\"",
		"\n", "\\n",
		"\r", "\\r",
		"\t", "\\t",
	)
	return "\"" + replacer.Replace(value) + "\""
}

func folderExportPaths(folders []Folder) map[int64]string {
	byID := make(map[int64]Folder, len(folders))
	siblings := map[int64][]Folder{}
	rootKey := int64(0)
	for _, folder := range folders {
		byID[folder.ID] = folder
		key := rootKey
		if folder.ParentID != nil {
			key = *folder.ParentID
		}
		siblings[key] = append(siblings[key], folder)
	}

	leafNames := map[int64]string{}
	for _, group := range siblings {
		bases := make([]string, len(group))
		keys := make([]string, len(group))
		counts := map[string]int{}
		for index, folder := range group {
			bases[index] = sanitizeExportName(folder.Name, "未命名文件夹")
			keys[index] = strings.ToLower(bases[index])
			counts[keys[index]]++
		}
		for index, folder := range group {
			base := bases[index]
			if counts[keys[index]] > 1 {
				leafNames[folder.ID] = fmt.Sprintf("%s (%d)", base, folder.ID)
			} else {
				leafNames[folder.ID] = base
			}
		}
	}

	result := make(map[int64]string, len(folders))
	for _, folder := range folders {
		components := []string{}
		current := &folder
		seen := map[int64]bool{}
		for current != nil {
			if seen[current.ID] {
				break
			}
			seen[current.ID] = true
			name, ok := leafNames[current.ID]
			if !ok {
				name = sanitizeExportName(current.Name, "未命名文件夹")
			}
			components = append(components, name)
			if current.ParentID == nil {
				break
			}
			parent, ok := byID[*current.ParentID]
			if !ok {
				break
			}
			current = &parent
		}
		for left, right := 0, len(components)-1; left < right; left, right = left+1, right-1 {
			components[left], components[right] = components[right], components[left]
		}
		result[folder.ID] = strings.Join(components, "/")
	}
	return result
}

func uniqueExportFilename(prompt Prompt, directory string, used map[string]bool) string {
	base := sanitizeExportName(prompt.Title, "未命名提示词")
	key := func(name string) string { return strings.ToLower(directory + "/" + name) }

	candidate := base + ".md"
	if !used[key(candidate)] {
		used[key(candidate)] = true
		return candidate
	}

	candidate = fmt.Sprintf("%s (%d).md", base, prompt.ID)
	if !used[key(candidate)] {
		used[key(candidate)] = true
		return candidate
	}

	suffix := 2
	for {
		if !used[key(candidate)] {
			used[key(candidate)] = true
			break
		}
		candidate = fmt.Sprintf("%s (%d-%d).md", base, prompt.ID, suffix)
		suffix++
	}
	return candidate
}

func sanitizeExportName(value, fallback string) string {
	cleaned := strings.Map(func(r rune) rune {
		switch r {
		case '/', '\\', ':', '*', '?', '"', '<', '>', '|':
			return '-'
		case '\n', '\r', '\t':
			return '-'
		}
		if unicode.IsControl(r) {
			return '-'
		}
		return r
	}, value)
	cleaned = strings.TrimSpace(cleaned)
	cleaned = strings.Trim(cleaned, ".")
	// Windows caps a path component at 255 UTF-16 units; stay well below and
	// count UTF-8 bytes like the macOS implementation so emoji cannot overflow.
	for len(cleaned) > 180 && cleaned != "" {
		_, size := utf8.DecodeLastRuneInString(cleaned)
		cleaned = cleaned[:len(cleaned)-size]
	}
	if cleaned == "" {
		cleaned = fallback
	}
	if windowsReservedNames[strings.ToUpper(cleaned)] {
		cleaned = "_" + cleaned
	}
	// Windows also forbids names ending in a space or dot.
	cleaned = strings.TrimRight(cleaned, " .")
	if cleaned == "" {
		cleaned = fallback
	}
	return cleaned
}
