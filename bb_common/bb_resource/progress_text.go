package bb_resource

import (
	"fmt"
	"io"
	"math"
	"os"
	"strconv"
	"strings"
	"unicode"

	"golang.org/x/term"
)

func resourceFormatBytes(n int64) string {
	units := [...]string{"B", "KiB", "MiB", "GiB", "TiB", "PiB", "EiB"}
	value := float64(n)
	unit := 0
	for value >= 1024 && unit < len(units)-1 {
		value /= 1024
		unit++
	}
	digits := 0
	if unit > 0 && value < 100 {
		digits = 1
		if value < 10 {
			digits = 2
		}
	}
	number := strconv.FormatFloat(value, 'f', digits, 64)
	if digits > 0 {
		number = strings.TrimRight(strings.TrimRight(number, "0"), ".")
	}
	return number + " " + units[unit]
}

var resourceProgressLabels = map[string]string{
	"preparing": "准备中", "downloading": "下载中", "verifying": "校验文件",
	"archive_downloading": "下载归档", "archive_verifying": "校验归档", "archive_ready": "归档已校验",
	"extracting": "提取文件", "file_ready": "文件已校验",
	"interrupted": "已中断", "failed": "准备失败", "cancelled": "已取消",
}

func resourceProgressText(s Snapshot) string {
	label := resourceProgressLabels[s.State]
	if label == "" || (s.FileName == "" && s.Total == 0) {
		return ""
	}
	var b strings.Builder
	if s.FileCount > 0 {
		fmt.Fprintf(&b, "[%d/%d] ", s.File+1, s.FileCount)
	}
	b.WriteString(label)
	if s.Total > 0 {
		switch s.State {
		case "verifying", "archive_verifying", "file_ready", "archive_ready":
			fmt.Fprintf(&b, "  %s", resourceFormatBytes(s.Total))
		default:
			// 完整收齐前不把舍入后的值显示为 100%。
			percent := math.Floor(float64(s.Bytes)/float64(s.Total)*10000) / 100
			fmt.Fprintf(&b, "  %s / %s  %s%%", resourceFormatBytes(s.Bytes), resourceFormatBytes(s.Total), strconv.FormatFloat(percent, 'f', -1, 64))
		}
	}
	if s.BytesPerSecond > 0 {
		fmt.Fprintf(&b, "  %s/s", resourceFormatBytes(s.BytesPerSecond))
	}
	if s.FileName != "" {
		b.WriteString("  ")
		if strings.HasPrefix(s.State, "archive_") {
			b.WriteString("成员 ")
		}
		b.WriteString(strings.Map(func(r rune) rune {
			if unicode.IsControl(r) {
				return '?'
			}
			return r
		}, s.FileName))
	}
	return b.String()
}

type resourceCLIProgress struct {
	out      io.Writer
	terminal bool
	phase    string
	file     int
}

func (p *resourceCLIProgress) write(s Snapshot) {
	if !p.terminal && p.file == s.File && p.phase == s.State {
		return
	}
	p.file, p.phase = s.File, s.State
	line := resourceProgressText(s)
	if !p.terminal {
		fmt.Fprintln(p.out, line)
		return
	}
	if f, ok := p.out.(*os.File); ok {
		if columns, _, err := term.GetSize(int(f.Fd())); err == nil && columns > 1 {
			// 留出末列避免自动折行。非 ASCII 字符按最多两列预留。
			used := 0
			for i, r := range line {
				used++
				if r > unicode.MaxASCII {
					used++
				}
				if used >= columns {
					line = line[:i]
					break
				}
			}
		}
	}
	fmt.Fprintf(p.out, "\r\x1b[2K%s", line)
}
