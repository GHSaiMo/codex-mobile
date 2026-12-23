package main

import (
	"bytes"
	"encoding/base64"
	"image"
	_ "image/jpeg"
	_ "image/png"
	"net/url"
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

func supportedImage(data []byte, upload bool) bool {
	if len(data) == 0 || len(data) > 10<<20 {
		return false
	}
	config, format, err := image.DecodeConfig(bytes.NewReader(data))
	if err != nil || config.Height <= 0 || config.Width <= 0 || config.Width > 8192 || config.Height > 8192 || config.Width*config.Height > 24000000 {
		return false
	}
	if upload {
		return format == "jpeg" && len(data) <= 1536<<10 && config.Width <= 1920 && config.Height <= 1920
	}
	return format == "jpeg" || format == "png"
}

func (c *rpc) readImage(thread string, query url.Values) (any, error) {
	idx, err := strconv.Atoi(query.Get("index"))
	ref := imageRef{TurnID: query.Get("turn"), ItemID: query.Get("item"), Index: idx, SourceKey: query.Get("source")}
	if err != nil || !ref.valid() {
		return nil, errInput
	}
	args := wire{"threadId": thread, "turnId": ref.TurnID, "itemId": ref.ItemID, "index": ref.Index}
	if ref.SourceKey != "" {
		args["sourceKey"] = ref.SourceKey
	}
	var out struct{ URL, Result string }
	if err = c.call("thread/images/read", args, &out); err != nil {
		return nil, err
	}
	content := out.Result
	if out.URL != "" {
		prefix, raw, ok := strings.Cut(out.URL, ",")
		if !ok || (prefix != "data:image/jpeg;base64" && prefix != "data:image/png;base64") {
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
	return wire{"image": data}, nil
}
