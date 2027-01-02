package main

import (
	"bytes"
	"encoding/base64"
	"encoding/binary"
	"image"
	"image/color"
	_ "image/gif"
	"image/jpeg"
	"image/png"
	"io"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
)

// Images are inline bytes from a user-selected photo or a saved App Server
// item. Never open a client-supplied path or fetch a transcript URL.
type imageRef struct {
	TurnID    string `json:"turnId"`
	ItemID    string `json:"itemId"`
	Index     int    `json:"index"`
	SourceKey string `json:"sourceKey,omitempty"`
}

func (r imageRef) valid() bool {
	return r.TurnID != "" && r.ItemID != "" && len(r.TurnID) <= 150 && len(r.ItemID) <= 180 && len(r.SourceKey) <= 512 && r.Index >= 0 && r.Index <= 1000
}

func isImageExt(ext string) bool {
	switch strings.ToLower(ext) {
	case ".png", ".jpg", ".jpeg", ".gif", ".webp":
		return true
	}
	return false
}

// A desktop localImage is a structured, absolute file path. Never resolve a
// URL or a relative reference from the accompanying display text.
func validLocalImagePath(path string) bool {
	return len(path) <= 2048 && filepath.IsAbs(path) && validReference(path) && isImageExt(filepath.Ext(path))
}

func validImageSize(size string) bool {
	return size == "" || size == "thumb" || size == "preview"
}

func webpDimensions(data []byte) (int, int, bool) {
	if len(data) < 30 || !bytes.Equal(data[0:4], []byte("RIFF")) || !bytes.Equal(data[8:12], []byte("WEBP")) {
		return 0, 0, false
	}
	var w, h int
	switch string(data[12:16]) {
	case "VP8 ":
		if data[23] != 0x9d || data[24] != 0x01 || data[25] != 0x2a {
			return 0, 0, false
		}
		w = int(binary.LittleEndian.Uint16(data[26:28]) & 0x3fff)
		h = int(binary.LittleEndian.Uint16(data[28:30]) & 0x3fff)
	case "VP8L":
		if data[20] != 0x2f {
			return 0, 0, false
		}
		bits := binary.LittleEndian.Uint32(data[21:25])
		w = int(bits&0x3fff) + 1
		h = int((bits>>14)&0x3fff) + 1
	case "VP8X":
		w = 1 + (int(data[24]) | (int(data[25]) << 8) | (int(data[26]) << 16))
		h = 1 + (int(data[27]) | (int(data[28]) << 8) | (int(data[29]) << 16))
	default:
		return 0, 0, false
	}
	if w <= 0 || h <= 0 || w > 8192 || h > 8192 || w*h > 24000000 {
		return 0, 0, false
	}
	return w, h, true
}

func supportedImage(data []byte, upload bool) bool {
	if len(data) == 0 || len(data) > 10<<20 {
		return false
	}
	if !upload {
		if _, _, ok := webpDimensions(data); ok {
			return true
		}
	}
	config, format, err := image.DecodeConfig(bytes.NewReader(data))
	if err != nil || config.Height <= 0 || config.Width <= 0 || config.Width > 8192 || config.Height > 8192 || config.Width*config.Height > 24000000 {
		return false
	}
	if upload {
		return format == "jpeg" && len(data) <= 1536<<10 && config.Width <= 1920 && config.Height <= 1920
	}
	return format == "jpeg" || format == "png" || format == "gif"
}

func documentImageFormat(name string, data []byte) bool {
	if !supportedImage(data, false) {
		return false
	}
	switch strings.ToLower(filepath.Ext(name)) {
	case ".png":
		return bytes.HasPrefix(data, []byte("\x89PNG\r\n\x1a\n"))
	case ".jpg", ".jpeg":
		return bytes.HasPrefix(data, []byte{0xff, 0xd8, 0xff})
	case ".gif":
		return bytes.HasPrefix(data, []byte("GIF87a")) || bytes.HasPrefix(data, []byte("GIF89a"))
	case ".webp":
		_, _, ok := webpDimensions(data)
		return ok
	}
	return false
}

func resizeImageBytes(data []byte, sizeMode string) []byte {
	var maxDim, quality, skipBytes int
	switch sizeMode {
	case "thumb":
		maxDim, quality, skipBytes = 420, 80, 90<<10
	case "preview":
		maxDim, quality, skipBytes = 1280, 85, 320<<10
	default:
		return data
	}
	cfg, format, err := image.DecodeConfig(bytes.NewReader(data))
	if err != nil || cfg.Width <= 0 || cfg.Height <= 0 {
		return data
	}
	if max(cfg.Width, cfg.Height) <= maxDim && len(data) <= skipBytes {
		return data
	}
	src, _, err := image.Decode(bytes.NewReader(data))
	if err != nil {
		return data
	}
	bounds := src.Bounds()
	srcW, srcH := bounds.Dx(), bounds.Dy()
	if srcW <= 0 || srcH <= 0 {
		return data
	}
	dstW, dstH := srcW, srcH
	if srcW > maxDim || srcH > maxDim {
		if srcW >= srcH {
			dstW = maxDim
			dstH = max(1, (srcH*maxDim+srcW/2)/srcW)
		} else {
			dstH = maxDim
			dstW = max(1, (srcW*maxDim+srcH/2)/srcH)
		}
	}
	var outImg image.Image = src
	if dstW < srcW || dstH < srcH {
		outImg = downsampleAreaRGBA(src, dstW, dstH)
	}
	var buf bytes.Buffer
	if format == "png" && sizeMode == "preview" && hasNonOpaqueAlpha(outImg) {
		if err := png.Encode(&buf, outImg); err != nil {
			return data
		}
	} else {
		if err := jpeg.Encode(&buf, outImg, &jpeg.Options{Quality: quality}); err != nil {
			return data
		}
	}
	if buf.Len() == 0 || (dstW == srcW && dstH == srcH && buf.Len() >= len(data)) {
		return data
	}
	return buf.Bytes()
}

func downsampleAreaRGBA(src image.Image, dstW, dstH int) *image.RGBA {
	switch img := src.(type) {
	case *image.RGBA:
		return downsampleAreaRGBAFast(img, dstW, dstH)
	case *image.NRGBA:
		return downsampleAreaNRGBAFast(img, dstW, dstH)
	case *image.YCbCr:
		return downsampleAreaYCbCrFast(img, dstW, dstH)
	default:
		return downsampleAreaRGBAGeneric(src, dstW, dstH)
	}
}

func downsampleAreaRGBAFast(src *image.RGBA, dstW, dstH int) *image.RGBA {
	b := src.Bounds()
	srcW, srcH := b.Dx(), b.Dy()
	dst := image.NewRGBA(image.Rect(0, 0, dstW, dstH))
	for dy := 0; dy < dstH; dy++ {
		sy0 := b.Min.Y + (dy*srcH)/dstH
		sy1 := b.Min.Y + ((dy+1)*srcH)/dstH
		if sy1 <= sy0 {
			sy1 = min(b.Max.Y, sy0+1)
		}
		for dx := 0; dx < dstW; dx++ {
			sx0 := b.Min.X + (dx*srcW)/dstW
			sx1 := b.Min.X + ((dx+1)*srcW)/dstW
			if sx1 <= sx0 {
				sx1 = min(b.Max.X, sx0+1)
			}
			var rSum, gSum, bSum, aSum, count uint64
			for sy := sy0; sy < sy1; sy++ {
				rowOff := src.PixOffset(sx0, sy)
				for sx := sx0; sx < sx1; sx++ {
					rSum += uint64(src.Pix[rowOff+0])
					gSum += uint64(src.Pix[rowOff+1])
					bSum += uint64(src.Pix[rowOff+2])
					aSum += uint64(src.Pix[rowOff+3])
					rowOff += 4
					count++
				}
			}
			if count == 0 {
				continue
			}
			off := dst.PixOffset(dx, dy)
			dst.Pix[off+0] = uint8(((rSum * 0x101) / count) >> 8)
			dst.Pix[off+1] = uint8(((gSum * 0x101) / count) >> 8)
			dst.Pix[off+2] = uint8(((bSum * 0x101) / count) >> 8)
			dst.Pix[off+3] = uint8(((aSum * 0x101) / count) >> 8)
		}
	}
	return dst
}

func downsampleAreaNRGBAFast(src *image.NRGBA, dstW, dstH int) *image.RGBA {
	b := src.Bounds()
	srcW, srcH := b.Dx(), b.Dy()
	dst := image.NewRGBA(image.Rect(0, 0, dstW, dstH))
	for dy := 0; dy < dstH; dy++ {
		sy0 := b.Min.Y + (dy*srcH)/dstH
		sy1 := b.Min.Y + ((dy+1)*srcH)/dstH
		if sy1 <= sy0 {
			sy1 = min(b.Max.Y, sy0+1)
		}
		for dx := 0; dx < dstW; dx++ {
			sx0 := b.Min.X + (dx*srcW)/dstW
			sx1 := b.Min.X + ((dx+1)*srcW)/dstW
			if sx1 <= sx0 {
				sx1 = min(b.Max.X, sx0+1)
			}
			var rSum, gSum, bSum, aSum, count uint64
			for sy := sy0; sy < sy1; sy++ {
				rowOff := src.PixOffset(sx0, sy)
				for sx := sx0; sx < sx1; sx++ {
					a := uint32(src.Pix[rowOff+3])
					switch a {
					case 0xff:
						rSum += uint64(uint32(src.Pix[rowOff+0]) * 0x101)
						gSum += uint64(uint32(src.Pix[rowOff+1]) * 0x101)
						bSum += uint64(uint32(src.Pix[rowOff+2]) * 0x101)
						aSum += 0xffff
					case 0:
						// Zero alpha contributes 0 to all premultiplied channels.
					default:
						r := (uint32(src.Pix[rowOff+0]) * 0x101 * a) / 0xff
						g := (uint32(src.Pix[rowOff+1]) * 0x101 * a) / 0xff
						bl := (uint32(src.Pix[rowOff+2]) * 0x101 * a) / 0xff
						rSum += uint64(r)
						gSum += uint64(g)
						bSum += uint64(bl)
						aSum += uint64(a * 0x101)
					}
					rowOff += 4
					count++
				}
			}
			if count == 0 {
				continue
			}
			off := dst.PixOffset(dx, dy)
			dst.Pix[off+0] = uint8((rSum / count) >> 8)
			dst.Pix[off+1] = uint8((gSum / count) >> 8)
			dst.Pix[off+2] = uint8((bSum / count) >> 8)
			dst.Pix[off+3] = uint8((aSum / count) >> 8)
		}
	}
	return dst
}

func downsampleAreaYCbCrFast(src *image.YCbCr, dstW, dstH int) *image.RGBA {
	b := src.Bounds()
	srcW, srcH := b.Dx(), b.Dy()
	dst := image.NewRGBA(image.Rect(0, 0, dstW, dstH))
	for dy := 0; dy < dstH; dy++ {
		sy0 := b.Min.Y + (dy*srcH)/dstH
		sy1 := b.Min.Y + ((dy+1)*srcH)/dstH
		if sy1 <= sy0 {
			sy1 = min(b.Max.Y, sy0+1)
		}
		for dx := 0; dx < dstW; dx++ {
			sx0 := b.Min.X + (dx*srcW)/dstW
			sx1 := b.Min.X + ((dx+1)*srcW)/dstW
			if sx1 <= sx0 {
				sx1 = min(b.Max.X, sx0+1)
			}
			var rSum, gSum, bSum, count uint64
			for sy := sy0; sy < sy1; sy++ {
				yOff := src.YOffset(sx0, sy)
				for sx := sx0; sx < sx1; sx++ {
					cOff := src.COffset(sx, sy)
					r, g, bl, _ := (color.YCbCr{Y: src.Y[yOff], Cb: src.Cb[cOff], Cr: src.Cr[cOff]}).RGBA()
					rSum += uint64(r)
					gSum += uint64(g)
					bSum += uint64(bl)
					yOff++
					count++
				}
			}
			if count == 0 {
				continue
			}
			off := dst.PixOffset(dx, dy)
			dst.Pix[off+0] = uint8((rSum / count) >> 8)
			dst.Pix[off+1] = uint8((gSum / count) >> 8)
			dst.Pix[off+2] = uint8((bSum / count) >> 8)
			dst.Pix[off+3] = 0xff
		}
	}
	return dst
}

func downsampleAreaRGBAGeneric(src image.Image, dstW, dstH int) *image.RGBA {
	b := src.Bounds()
	srcW, srcH := b.Dx(), b.Dy()
	dst := image.NewRGBA(image.Rect(0, 0, dstW, dstH))
	for dy := 0; dy < dstH; dy++ {
		sy0 := b.Min.Y + (dy*srcH)/dstH
		sy1 := b.Min.Y + ((dy+1)*srcH)/dstH
		if sy1 <= sy0 {
			sy1 = min(b.Max.Y, sy0+1)
		}
		for dx := 0; dx < dstW; dx++ {
			sx0 := b.Min.X + (dx*srcW)/dstW
			sx1 := b.Min.X + ((dx+1)*srcW)/dstW
			if sx1 <= sx0 {
				sx1 = min(b.Max.X, sx0+1)
			}
			var rSum, gSum, bSum, aSum, count uint64
			for sy := sy0; sy < sy1; sy++ {
				for sx := sx0; sx < sx1; sx++ {
					r, g, bl, a := src.At(sx, sy).RGBA()
					rSum += uint64(r)
					gSum += uint64(g)
					bSum += uint64(bl)
					aSum += uint64(a)
					count++
				}
			}
			if count == 0 {
				continue
			}
			off := dst.PixOffset(dx, dy)
			dst.Pix[off+0] = uint8((rSum / count) >> 8)
			dst.Pix[off+1] = uint8((gSum / count) >> 8)
			dst.Pix[off+2] = uint8((bSum / count) >> 8)
			dst.Pix[off+3] = uint8((aSum / count) >> 8)
		}
	}
	return dst
}

func hasNonOpaqueAlpha(img image.Image) bool {
	b := img.Bounds()
	stepX := max(1, b.Dx()/32)
	stepY := max(1, b.Dy()/32)
	switch typed := img.(type) {
	case *image.YCbCr:
		return false
	case *image.RGBA:
		for y := b.Min.Y; y < b.Max.Y; y += stepY {
			for x := b.Min.X; x < b.Max.X; x += stepX {
				if uint32(typed.Pix[typed.PixOffset(x, y)+3])*0x101 < 0xf800 {
					return true
				}
			}
		}
		return false
	case *image.NRGBA:
		for y := b.Min.Y; y < b.Max.Y; y += stepY {
			for x := b.Min.X; x < b.Max.X; x += stepX {
				if uint32(typed.Pix[typed.PixOffset(x, y)+3])*0x101 < 0xf800 {
					return true
				}
			}
		}
		return false
	}
	for y := b.Min.Y; y < b.Max.Y; y += stepY {
		for x := b.Min.X; x < b.Max.X; x += stepX {
			_, _, _, a := img.At(x, y).RGBA()
			if a < 0xf800 {
				return true
			}
		}
	}
	return false
}

func isBlockedDirSegment(seg, prev string) bool {
	if seg == "" || strings.TrimSpace(seg) != seg {
		return true
	}
	lower := strings.ToLower(seg)
	switch lower {
	case ".ssh", ".gnupg", ".aws", ".azure", ".gcp", ".kube", ".docker", ".password-store",
		".mgy-secrets", ".codex-mobile", ".git", ".config",
		"node_modules", "vendor", "private-docs", "private_docs",
		"keychain", "keychains", "cookies", "secrets", "credentials", "passwords":
		return true
	}
	if strings.HasPrefix(seg, ".") && lower != ".codex" && lower != ".gemini" && lower != ".claude" {
		return true
	}
	if prev != "" && strings.EqualFold(prev, "library") {
		switch lower {
		case "mail", "messages", "safari", "accounts", "application support":
			return true
		}
	}
	return false
}

// safeRootDir rejects filesystem roots and any directory containing a blocked
// sensitive segment (e.g. ~/.ssh/project or /Volumes/Ext/.ssh/project) so a
// thread cwd can never mask sensitive directories during path validation.
func safeRootDir(dir string) bool {
	if dir == "" || !filepath.IsAbs(dir) {
		return false
	}
	clean := filepath.Clean(dir)
	if filepath.Dir(clean) == clean {
		return false
	}
	rest := strings.TrimPrefix(clean, filepath.VolumeName(clean))
	rest = strings.Trim(filepath.ToSlash(rest), "/")
	if rest == "" {
		return false
	}
	parts := strings.Split(rest, "/")
	for i, seg := range parts {
		prev := ""
		if i > 0 {
			prev = parts[i-1]
		}
		if isBlockedDirSegment(seg, prev) {
			return false
		}
	}
	return true
}

// safeLocalFileRelative validates a relative path beneath an allowed root for
// verified links (images and documents) from saved Codex replies.
func safeLocalFileRelative(rel string) bool {
	if len(rel) == 0 || len(rel) > 1024 || !filepath.IsLocal(rel) || filepath.ToSlash(filepath.Clean(rel)) != rel {
		return false
	}
	parts := strings.Split(rel, "/")
	for i, seg := range parts {
		if seg == "" || strings.TrimSpace(seg) != seg {
			return false
		}
		lower := strings.ToLower(seg)
		isLeaf := i == len(parts)-1
		if isLeaf {
			if strings.HasPrefix(seg, ".") || strings.Contains(lower, "secret") || strings.Contains(lower, "credential") ||
				strings.Contains(lower, "keychain") || strings.Contains(lower, "cookie") ||
				strings.HasPrefix(lower, "id_") || strings.HasPrefix(lower, "auth.") {
				return false
			}
			switch strings.ToLower(filepath.Ext(seg)) {
			case ".pem", ".p12", ".pfx", ".key", ".env", ".mobileprovision", ".keystore", ".jks":
				return false
			}
			continue
		}
		prev := ""
		if i > 0 {
			prev = parts[i-1]
		}
		if isBlockedDirSegment(seg, prev) {
			return false
		}
	}
	return true
}

func safeLocalImageRelative(rel string) bool {
	return safeLocalFileRelative(rel)
}

func allowedImageRoots(cwd string) []string {
	var raw []string
	if cwd != "" && safeRootDir(cwd) {
		canonCwd := canonicalIfPresent(cwd)
		if safeRootDir(canonCwd) {
			raw = append(raw, canonCwd)
		}
	}
	if home, err := os.UserHomeDir(); err == nil && home != "" {
		raw = append(raw, home)
	}
	if tmp := os.TempDir(); tmp != "" {
		raw = append(raw, tmp)
	}
	if !windowsHost {
		raw = append(raw, "/tmp", "/private/tmp")
	}
	var roots []string
	seen := map[string]bool{}
	for _, r := range raw {
		c := canonicalIfPresent(r)
		if !filepath.IsAbs(c) || filepath.Dir(c) == c {
			continue
		}
		key := c
		if windowsHost {
			key = strings.ToLower(c)
		}
		if !seen[key] {
			seen[key] = true
			roots = append(roots, c)
		}
	}
	return roots
}

// Normalize OS-standard top-level temp symlink prefixes (e.g. /tmp -> /private/tmp,
// /var/folders -> /private/var/folders on macOS) without following symlinks in user files.
func normalizeTempPrefix(clean string) string {
	if windowsHost {
		return clean
	}
	for _, base := range []string{filepath.Clean(os.TempDir()), "/tmp"} {
		if base == "" || base == "/" {
			continue
		}
		real := canonicalIfPresent(base)
		if real == base {
			continue
		}
		rel, err := filepath.Rel(base, clean)
		if err == nil && filepath.IsLocal(rel) && rel != "." {
			return filepath.Join(real, rel)
		}
	}
	return clean
}

func normalizeVerifiedLocalInput(rawPath string) (string, error) {
	p := strings.TrimSpace(rawPath)
	if len(p) == 0 || len(p) > 2048 {
		return "", errDenied
	}
	lower := strings.ToLower(p)
	if strings.HasPrefix(lower, "file://") || strings.HasPrefix(lower, "sandbox:") {
		u, parseErr := url.Parse(p)
		if parseErr != nil || u.User != nil || u.RawQuery != "" {
			return "", errDenied
		}
		if u.Host != "" && !(strings.EqualFold(u.Scheme, "file") && strings.EqualFold(u.Host, "localhost")) {
			return "", errDenied
		}
		p = fileRef(u.Path)
	}
	p = fileRef(p)
	if strings.HasPrefix(p, "~/") {
		home, homeErr := os.UserHomeDir()
		if homeErr != nil || home == "" {
			return "", errDenied
		}
		return filepath.Join(home, filepath.FromSlash(strings.TrimPrefix(p, "~/"))), nil
	}
	return filepath.FromSlash(p), nil
}

// validateVerifiedLocalPath normalizes and checks a local path already verified
// against a saved Codex thread item, enforcing allowed roots, sensitive-segment
// screening, and the caller's extension predicate.
func validateVerifiedLocalPath(rawPath, cwd string, allowExt func(string) bool) (cleanPath, rootDir, relSlash string, err error) {
	p, err := normalizeVerifiedLocalInput(rawPath)
	if err != nil {
		return "", "", "", err
	}
	if !filepath.IsAbs(p) {
		if cwd == "" || !filepath.IsAbs(cwd) {
			return "", "", "", errDenied
		}
		p = filepath.Join(cwd, p)
	}
	clean := filepath.Clean(p)
	if !validReference(filepath.ToSlash(clean)) || !allowExt(filepath.Ext(clean)) {
		return "", "", "", errDenied
	}
	clean = normalizeTempPrefix(clean)

	bestRoot, bestRel := "", ""
	for _, candidate := range allowedImageRoots(cwd) {
		rel, relErr := filepath.Rel(candidate, clean)
		if relErr != nil || !filepath.IsLocal(rel) || rel == "." {
			continue
		}
		if len(candidate) > len(bestRoot) {
			bestRoot = candidate
			bestRel = filepath.ToSlash(rel)
		}
	}
	if bestRoot == "" || !safeLocalFileRelative(bestRel) {
		return "", "", "", errDenied
	}
	// Defense-in-depth: if the normalized path falls under HOME or Temp, a deeper
	// cwd must never mask a sensitive ancestor segment between that standard root and clean.
	for _, stdRoot := range allowedImageRoots("") {
		rel, relErr := filepath.Rel(stdRoot, clean)
		if relErr == nil && filepath.IsLocal(rel) && rel != "." {
			if !safeLocalFileRelative(filepath.ToSlash(rel)) {
				return "", "", "", errDenied
			}
		}
	}
	return clean, bestRoot, bestRel, nil
}

// validateVerifiedImagePath normalizes and checks an image path that was already
// verified against a saved Codex thread item (user attachment, agentMessage
// link, imageView path or imageGeneration savedPath).
func validateVerifiedImagePath(rawPath, cwd string) (cleanPath, rootDir, relSlash string, err error) {
	return validateVerifiedLocalPath(rawPath, cwd, isImageExt)
}

// loadVerifiedLocalImage opens an already-verified local image directly via os.OpenRoot.
// Prefer rpc.readVerifiedImageViaRPC on desktop hosts so LaunchAgents do not stall on
// macOS TCC prompts for protected folders like ~/Documents.
func loadVerifiedLocalImage(rawPath, cwd, sizeMode string) (string, []byte, error) {
	if !validImageSize(sizeMode) {
		return "", nil, errInput
	}
	_, bestRoot, bestRel, err := validateVerifiedImagePath(rawPath, cwd)
	if err != nil {
		return "", nil, err
	}
	root, err := os.OpenRoot(bestRoot)
	if err != nil {
		return "", nil, errDenied
	}
	defer root.Close()
	for parent := filepath.Dir(bestRel); parent != "."; parent = filepath.Dir(parent) {
		st, err := root.Lstat(parent)
		if err != nil || !st.IsDir() {
			return "", nil, errDenied
		}
	}
	before, err := root.Lstat(bestRel)
	if err != nil || !before.Mode().IsRegular() || before.Size() <= 0 || before.Size() > documentLimit {
		return "", nil, errDenied
	}
	f, err := openIndexed(root, bestRel)
	if err != nil {
		return "", nil, errDenied
	}
	defer f.Close()
	st, err := f.Stat()
	if err != nil || !os.SameFile(st, before) || !st.Mode().IsRegular() || !singleLink(f, st) {
		return "", nil, errDenied
	}
	data, err := io.ReadAll(io.LimitReader(f, documentLimit+1))
	if err != nil || int64(len(data)) > documentLimit || !documentImageFormat(bestRel, data) {
		return "", nil, errDenied
	}
	return filepath.Base(bestRel), resizeImageBytes(data, sizeMode), nil
}

// verifyNoSymlinkPath verifies via App Server fs/getMetadata that no ancestor
// directory between the allowed root and clean is a symlink, closing intermediate
// directory symlink escapes without triggering local LaunchAgent TCC prompts.
func (c *rpc) verifyNoSymlinkPath(clean, bestRoot, bestRel string) error {
	walkRoot := bestRoot
	walkRel := bestRel
	foundStd := false
	for _, stdRoot := range allowedImageRoots("") {
		rel, err := filepath.Rel(stdRoot, clean)
		if err == nil && filepath.IsLocal(rel) && rel != "." {
			if !foundStd || len(stdRoot) < len(walkRoot) {
				walkRoot = stdRoot
				walkRel = filepath.ToSlash(rel)
				foundStd = true
			}
		}
	}
	checkDir := func(dirPath string) error {
		var meta struct {
			IsDirectory bool `json:"isDirectory"`
			IsSymlink   bool `json:"isSymlink"`
		}
		if err := c.call("fs/getMetadata", wire{"path": dirPath}, &meta); err != nil {
			return err
		}
		if !meta.IsDirectory || meta.IsSymlink {
			return errDenied
		}
		return nil
	}
	if !foundStd {
		if err := checkDir(walkRoot); err != nil {
			return err
		}
	}
	parts := strings.Split(walkRel, "/")
	cur := walkRoot
	for i := 0; i < len(parts)-1; i++ {
		cur = filepath.Join(cur, parts[i])
		if err := checkDir(cur); err != nil {
			return err
		}
	}
	return nil
}

// readVerifiedImageViaRPC reads an already-verified image through the shared Codex
// App Server (`fs/getMetadata` + `fs/readFile`), matching how Codex Desktop renders
// local images without triggering LaunchAgent TCC prompts on macOS.
func (c *rpc) readVerifiedImageViaRPC(rawPath, cwd, sizeMode string) (string, []byte, error) {
	if !validImageSize(sizeMode) {
		return "", nil, errInput
	}
	clean, bestRoot, bestRel, err := validateVerifiedImagePath(rawPath, cwd)
	if err != nil {
		return "", nil, err
	}
	if err := c.verifyNoSymlinkPath(clean, bestRoot, bestRel); err != nil {
		return "", nil, errDenied
	}
	var meta struct {
		IsDirectory bool   `json:"isDirectory"`
		IsFile      bool   `json:"isFile"`
		IsSymlink   bool   `json:"isSymlink"`
		SizeBytes   *int64 `json:"sizeBytes"`
	}
	if err := c.call("fs/getMetadata", wire{"path": clean}, &meta); err != nil {
		return "", nil, errDenied
	}
	if !meta.IsFile || meta.IsDirectory || meta.IsSymlink {
		return "", nil, errDenied
	}
	if meta.SizeBytes != nil && (*meta.SizeBytes <= 0 || *meta.SizeBytes > documentLimit) {
		return "", nil, errDenied
	}
	var out struct {
		DataBase64 string `json:"dataBase64"`
	}
	if err := c.call("fs/readFile", wire{"path": clean}, &out); err != nil {
		return "", nil, errDenied
	}
	if len(out.DataBase64) == 0 || len(out.DataBase64) > 14<<20 {
		return "", nil, errDenied
	}
	data, err := base64.StdEncoding.DecodeString(out.DataBase64)
	if err != nil || len(data) == 0 || len(data) > documentLimit || !documentImageFormat(bestRel, data) {
		return "", nil, errDenied
	}
	return filepath.Base(bestRel), resizeImageBytes(data, sizeMode), nil
}

func (c *rpc) threadCwd(thread string) string {
	var t struct{ Thread threadSummary }
	if err := c.call("thread/read", wire{"threadId": thread, "includeTurns": false}, &t); err != nil || t.Thread.ID != thread {
		return ""
	}
	return t.Thread.Cwd
}

// Absolute paths can also belong to the thread's project, e.g. on another
// drive. Reuse the same URI/tilde normalization as validateVerifiedLocalPath
// so home/temp paths avoid an extra thread/read RPC and never diverge in parsing.
func (c *rpc) imageCwd(thread, rawPath string) string {
	path, err := normalizeVerifiedLocalInput(rawPath)
	if err != nil {
		return ""
	}
	if filepath.IsAbs(path) {
		clean := normalizeTempPrefix(filepath.Clean(path))
		for _, root := range allowedImageRoots("") {
			if hostContains(root, clean) {
				return ""
			}
		}
	}
	return c.threadCwd(thread)
}

func (c *rpc) readItemLocalImage(thread string, ref imageRef, sizeMode string) (any, error) {
	if !validImageSize(sizeMode) {
		return nil, errInput
	}
	var result struct {
		Data []struct {
			TurnID string
			Item   struct {
				Type, ID, Path, SavedPath, Result string
				Content                           []struct{ Type, Path string }
			}
		}
	}
	params := wire{"threadId": thread, "turnId": ref.TurnID, "itemIds": []string{ref.ItemID}, "deferImages": true}
	if err := c.call("thread/items/read", params, &result); err != nil {
		return nil, err
	}
	if len(result.Data) != 1 || result.Data[0].TurnID != ref.TurnID {
		return nil, errDenied
	}
	it := result.Data[0].Item
	if it.ID != ref.ItemID {
		return nil, errDenied
	}
	var localPath string
	switch {
	case ref.SourceKey == "localImage":
		// Index is the position in the original content, including text.
		if it.Type != "userMessage" || ref.Index < 0 || ref.Index >= len(it.Content) {
			return nil, errDenied
		}
		part := it.Content[ref.Index]
		if part.Type != "localImage" || !validLocalImagePath(part.Path) {
			return nil, errDenied
		}
		localPath = part.Path
	case it.Type == "imageView":
		localPath = it.Path
	case it.Type == "imageGeneration":
		localPath = it.SavedPath
		if localPath == "" && it.Result != "" && len(it.Result) <= 14<<20 {
			data, err := base64.StdEncoding.DecodeString(it.Result)
			if err == nil && supportedImage(data, false) {
				return wire{"image": resizeImageBytes(data, sizeMode)}, nil
			}
		}
	default:
		return nil, errDenied
	}
	if localPath == "" {
		return nil, errDenied
	}
	cwd := c.imageCwd(thread, localPath)
	name, data, err := c.readVerifiedImageViaRPC(localPath, cwd, sizeMode)
	if err != nil {
		return nil, err
	}
	if ref.SourceKey == "localImage" {
		return wire{"image": data}, nil
	}
	return wire{"image": data, "name": name}, nil
}

func (c *rpc) readImage(thread string, query url.Values) (any, error) {
	idx, err := strconv.Atoi(query.Get("index"))
	ref := imageRef{TurnID: query.Get("turn"), ItemID: query.Get("item"), Index: idx, SourceKey: query.Get("source")}
	sizeMode := query.Get("size")
	if err != nil || !ref.valid() || !validImageSize(sizeMode) {
		return nil, errInput
	}
	if ref.SourceKey == "imageView" || ref.SourceKey == "imageGeneration" || ref.SourceKey == "localImage" {
		return c.readItemLocalImage(thread, ref, sizeMode)
	}
	args := wire{"threadId": thread, "turnId": ref.TurnID, "itemId": ref.ItemID, "index": ref.Index}
	if ref.SourceKey != "" {
		args["sourceKey"] = ref.SourceKey
	}
	var out struct{ URL, Result string }
	if err = c.call("thread/images/read", args, &out); err != nil {
		if ref.SourceKey == "" && ref.Index == 0 {
			if local, localErr := c.readItemLocalImage(thread, ref, sizeMode); localErr == nil {
				return local, nil
			}
		}
		return nil, err
	}
	content := out.Result
	if out.URL != "" {
		prefix, raw, ok := strings.Cut(out.URL, ",")
		if !ok || (prefix != "data:image/jpeg;base64" && prefix != "data:image/png;base64" && prefix != "data:image/gif;base64" && prefix != "data:image/webp;base64") {
			return nil, errInput
		}
		content = raw
	}
	if len(content) > 14<<20 {
		return nil, errInput
	}
	data, err := base64.StdEncoding.DecodeString(content)
	if err != nil || !supportedImage(data, false) {
		return nil, errInput
	}
	return wire{"image": resizeImageBytes(data, sizeMode)}, nil
}
