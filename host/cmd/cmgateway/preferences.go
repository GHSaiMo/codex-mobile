package main

import (
	"encoding/json"
	"errors"
)

// Callers resolve keys from a trusted catalog or fixed allowlist. The host
// supplies the write precondition. Never accept a file path or force reload.
func (c *rpc) writePreference(key string, value *bool, version string) (string, error) {
	if key == "" || version == "" {
		return "", errChanged
	}
	var out struct {
		Status, Version    string
		OverriddenMetadata *json.RawMessage
	}
	params := wire{"keyPath": key, "value": value, "mergeStrategy": "replace", "expectedVersion": version}
	if err := c.call("config/value/write", params, &out); err != nil {
		return "", err
	}
	if out.Status != "ok" || out.Version == "" || out.OverriddenMetadata != nil {
		return "", errors.New("configuration change not confirmed")
	}
	return out.Version, nil
}
