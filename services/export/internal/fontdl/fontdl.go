// Package fontdl 中文字体就绪：本地存在则跳过，否则从公开 CDN 下载。
// PDF 渲染（internal/render）依赖内嵌 CJK TTF；字体缺失时调用方降级 HTML 产物，不阻断导出。
//
// 字体：Noto Sans SC（可变字重 TTF），来源 google/fonts 仓库，SIL OFL 1.1 许可
// （许可全文见 https://openfontlicense.org ，本目录 README.md 亦有说明）。
package fontdl

import (
	"context"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"time"
)

// 手动拉取字体（CI/离线环境）：go generate ./services/export/internal/fontdl
//
//go:generate ../../assets/download_font.sh

const (
	// FileName 落盘文件名（google/fonts 上为可变字重版本，重命名为 Regular 便于引用）
	FileName = "NotoSansSC-Regular.ttf"
	// DefaultPath EXPORT_FONT_PATH 未配置时的默认路径（相对仓库根目录）
	DefaultPath = "services/export/assets/fonts/" + FileName
	// minFontSize 字体文件最小体积（17MB 左右；小于该值视为截断/错误页）
	minFontSize = 1 << 20
)

// sources 下载源按本机可达性排序：jsdelivr 优先（GitHub 直连慢），github raw 兜底。
var sources = []string{
	"https://cdn.jsdelivr.net/gh/google/fonts@main/ofl/notosanssc/NotoSansSC%5Bwght%5D.ttf",
	"https://raw.githubusercontent.com/google/fonts/main/ofl/notosanssc/NotoSansSC%5Bwght%5D.ttf",
}

// Ensure 确保 path 处存在可用字体：已存在则跳过；否则按 sources 顺序下载，
// 临时文件 + rename 原子落盘，避免并发/中断留下半截文件。
func Ensure(ctx context.Context, path string) error {
	if st, err := os.Stat(path); err == nil && st.Size() >= minFontSize {
		return nil
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return err
	}
	var lastErr error
	for _, src := range sources {
		if err := download(ctx, src, path); err != nil {
			lastErr = err
			continue
		}
		return nil
	}
	return fmt.Errorf("全部字体源下载失败: %w", lastErr)
}

// download 单源下载并校验 TTF 魔数（防 CDN 返回错误页）。
func download(ctx context.Context, url, path string) error {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return err
	}
	cli := &http.Client{Timeout: 180 * time.Second} // 字体约 17MB，慢源留足余量
	resp, err := cli.Do(req)
	if err != nil {
		return fmt.Errorf("%s: %w", url, err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("%s: HTTP %d", url, resp.StatusCode)
	}

	tmp := path + ".tmp"
	f, err := os.Create(tmp)
	if err != nil {
		return err
	}
	defer os.Remove(tmp) // 成功 rename 后为 no-op
	if _, err := io.Copy(f, resp.Body); err != nil {
		f.Close()
		return fmt.Errorf("%s: %w", url, err)
	}
	if err := f.Close(); err != nil {
		return err
	}
	// TTF 魔数：0x00010000（glyf 轮廓，gofpdf 仅支持该格式，不收 CFF/OTTO）
	head := make([]byte, 4)
	rf, err := os.Open(tmp)
	if err != nil {
		return err
	}
	if _, err := io.ReadFull(rf, head); err != nil {
		rf.Close()
		return fmt.Errorf("%s: 读取下载产物失败: %w", url, err)
	}
	rf.Close()
	if head[0] != 0x00 || head[1] != 0x01 || head[2] != 0x00 || head[3] != 0x00 {
		return fmt.Errorf("%s: 非 TrueType 字体（魔数 %x）", url, head)
	}
	if st, err := os.Stat(tmp); err != nil || st.Size() < minFontSize {
		return fmt.Errorf("%s: 字体体积异常", url)
	}
	return os.Rename(tmp, path)
}
