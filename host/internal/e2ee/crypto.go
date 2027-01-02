// Package e2ee implements zero-knowledge end-to-end encryption (modex-e2ee-v1)
// for Modex relay traffic: P-256 ECDH + RFC 5869 HKDF-SHA256 + AES-256-GCM.
//
// Domain-separated from antigravity-mobile (mgy-e2ee-v1) so credentials,
// pairing handshakes, and encrypted frames are strictly non-interchangeable.
package e2ee

import (
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/ecdh"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"
)

const (
	// NonceSize is the standard 96-bit AES-GCM nonce length.
	NonceSize = 12
	// KeySize is the 256-bit AES-256-GCM key length.
	KeySize = 32
	// PairSalt is the domain-separation salt for pairing handshake key derivation.
	PairSalt = "modex-e2ee-pair-v1"
	// DomainPrefix is the canonical domain tag for frame AADs.
	DomainPrefix = "modex-e2ee-v1"
	// DeviceInfoPrefix is the HKDF info prefix for per-device key derivation.
	DeviceInfoPrefix = "modex-e2ee-device-v1:"
)

type relayContextKey struct{}
type decryptedDeviceContextKey struct{}

// WithRelayTransport marks a connection/request context as having arrived through
// the untrusted reverse relay transport (unspoofable in-process StreamListener boundary).
func WithRelayTransport(ctx context.Context) context.Context {
	return context.WithValue(ctx, relayContextKey{}, true)
}

// IsRelayTransport reports whether the request arrived via the untrusted relay transport.
func IsRelayTransport(ctx context.Context) bool {
	if ctx == nil {
		return false
	}
	v, _ := ctx.Value(relayContextKey{}).(bool)
	return v
}

// WithE2EEDecrypted marks an inner request context as cryptographically authenticated
// and decrypted for deviceID inside /v1/e2ee/rpc or /v1/e2ee/stream.
func WithE2EEDecrypted(ctx context.Context, deviceID string) context.Context {
	return context.WithValue(ctx, decryptedDeviceContextKey{}, strings.TrimSpace(deviceID))
}

// DecryptedDeviceID returns the paired device ID that authenticated the E2EE envelope,
// or "" if the request did not pass through E2EE decryption.
func DecryptedDeviceID(ctx context.Context) string {
	if ctx == nil {
		return ""
	}
	v, _ := ctx.Value(decryptedDeviceContextKey{}).(string)
	return strings.TrimSpace(v)
}

// IsE2EEDecrypted reports whether the request was decrypted inside an E2EE handler.
func IsE2EEDecrypted(ctx context.Context) bool {
	return DecryptedDeviceID(ctx) != ""
}

// Identity holds the gateway's persistent P-256 ECDH keypair.
type Identity struct {
	priv *ecdh.PrivateKey
	pub  *ecdh.PublicKey
}

type persistedIdentity struct {
	Curve      string `json:"curve"`
	PrivateB64 string `json:"private_b64"`
	PublicB64  string `json:"public_b64"`
}

// GenerateIdentity creates a fresh ephemeral P-256 ECDH keypair.
func GenerateIdentity() (*Identity, error) {
	priv, err := ecdh.P256().GenerateKey(rand.Reader)
	if err != nil {
		return nil, fmt.Errorf("generate P-256 key: %w", err)
	}
	return &Identity{priv: priv, pub: priv.PublicKey()}, nil
}

// LoadOrCreateIdentity loads stateDir/e2ee_identity.json or generates and persists a new
// persistent P-256 keypair with mode 0600. Fails closed if an existing file is corrupt,
// a symlink, or not owned by the current user.
func LoadOrCreateIdentity(stateDir string) (*Identity, error) {
	path := filepath.Join(stateDir, "e2ee_identity.json")
	data, readErr := readPrivateFileNoFollow(path, 16<<10)
	if readErr == nil {
		var saved persistedIdentity
		if err := json.Unmarshal(data, &saved); err != nil {
			return nil, fmt.Errorf("corrupt e2ee identity %s: %w", path, err)
		}
		rawPriv, err := DecodeBase64Flexible(saved.PrivateB64)
		if err != nil {
			return nil, fmt.Errorf("corrupt e2ee identity %s: %w", path, err)
		}
		priv, err := ecdh.P256().NewPrivateKey(rawPriv)
		if err != nil {
			return nil, fmt.Errorf("invalid P-256 key in %s: %w", path, err)
		}
		return &Identity{priv: priv, pub: priv.PublicKey()}, nil
	}
	if !os.IsNotExist(readErr) {
		return nil, fmt.Errorf("read e2ee identity %s: %w", path, readErr)
	}

	id, err := GenerateIdentity()
	if err != nil {
		return nil, err
	}
	payload, err := json.MarshalIndent(persistedIdentity{
		Curve:      "P-256",
		PrivateB64: base64.RawURLEncoding.EncodeToString(id.priv.Bytes()),
		PublicB64:  id.PublicKeyB64(),
	}, "", "  ")
	if err != nil {
		return nil, err
	}
	if err := writeFileAtomic0600(path, payload); err != nil {
		return nil, fmt.Errorf("persist e2ee identity %s: %w", path, err)
	}
	return id, nil
}

func writeFileAtomic0600(path string, data []byte) error {
	dir := filepath.Dir(path)
	f, err := os.CreateTemp(dir, ".e2ee-id-")
	if err != nil {
		return err
	}
	tmp := f.Name()
	defer os.Remove(tmp)
	if err := f.Chmod(0600); err != nil {
		_ = f.Close()
		return err
	}
	if _, err := f.Write(data); err != nil {
		_ = f.Close()
		return err
	}
	if err := f.Sync(); err != nil {
		_ = f.Close()
		return err
	}
	if err := f.Close(); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}

// PublicKeyB64 returns the 65-byte uncompressed SEC1 P-256 public key as unpadded base64url.
func (id *Identity) PublicKeyB64() string {
	if id == nil || id.pub == nil {
		return ""
	}
	return base64.RawURLEncoding.EncodeToString(id.pub.Bytes())
}

// GatewayID returns a stable non-secret identifier derived from the persistent P-256 public key:
// "gw_" + first 16 hex chars of SHA-256(pub65Bytes).
func (id *Identity) GatewayID() string {
	if id == nil || id.pub == nil {
		return ""
	}
	sum := sha256.Sum256(id.pub.Bytes())
	return "gw_" + hex.EncodeToString(sum[:8])
}

// GatewayIDFromPubKeyB64 derives the same stable gateway ID from a base64-encoded 65B SEC1 key.
func GatewayIDFromPubKeyB64(pubB64 string) string {
	raw, err := DecodeBase64Flexible(pubB64)
	if err != nil || len(raw) != 65 || raw[0] != 0x04 {
		return ""
	}
	sum := sha256.Sum256(raw)
	return "gw_" + hex.EncodeToString(sum[:8])
}

// ECDH computes the 32-byte raw P-256 shared secret with a peer's 65-byte uncompressed public key.
func (id *Identity) ECDH(peerPubB64 string) ([]byte, error) {
	rawPeer, err := DecodeBase64Flexible(peerPubB64)
	if err != nil {
		return nil, fmt.Errorf("decode peer pubkey: %w", err)
	}
	if len(rawPeer) != 65 || rawPeer[0] != 0x04 {
		return nil, errors.New("peer pubkey must be 65-byte uncompressed P-256")
	}
	peerPub, err := ecdh.P256().NewPublicKey(rawPeer)
	if err != nil {
		return nil, fmt.Errorf("invalid peer P-256 pubkey: %w", err)
	}
	return id.priv.ECDH(peerPub)
}

// DecodeBase64Flexible decodes unpadded/padded base64url or standard base64.
func DecodeBase64Flexible(raw string) ([]byte, error) {
	s := strings.TrimSpace(raw)
	if s == "" {
		return nil, errors.New("empty base64 string")
	}
	if b, err := base64.RawURLEncoding.DecodeString(s); err == nil {
		return b, nil
	}
	if b, err := base64.URLEncoding.DecodeString(s); err == nil {
		return b, nil
	}
	if b, err := base64.StdEncoding.DecodeString(s); err == nil {
		return b, nil
	}
	return base64.RawStdEncoding.DecodeString(s)
}

// HKDFSHA256 implements single-block (32-byte) RFC 5869 HKDF-SHA256.
// Identical across Go, Swift CryptoKit, and Android JCA.
func HKDFSHA256(ikm, salt, info []byte) []byte {
	if len(salt) == 0 {
		salt = make([]byte, sha256.Size)
	}
	extract := hmac.New(sha256.New, salt)
	extract.Write(ikm)
	prk := extract.Sum(nil)

	expand := hmac.New(sha256.New, prk)
	expand.Write(info)
	expand.Write([]byte{0x01})
	return expand.Sum(nil)
}

// DerivePairKey derives the one-time 32-byte AES-256-GCM key for encrypted pairing.
func DerivePairKey(sharedSecret []byte, clientPubB64, gatewayPubB64 string) []byte {
	info := []byte("pair:" + strings.TrimSpace(clientPubB64) + ":" + strings.TrimSpace(gatewayPubB64))
	return HKDFSHA256(sharedSecret, []byte(PairSalt), info)
}

// DeriveDeviceKey derives the persistent 32-byte per-device AES-256-GCM key.
func DeriveDeviceKey(sharedSecret, salt []byte, deviceID string) []byte {
	info := []byte(DeviceInfoPrefix + strings.TrimSpace(deviceID))
	return HKDFSHA256(sharedSecret, salt, info)
}

// RandomBytes returns n cryptographically random bytes.
func RandomBytes(n int) ([]byte, error) {
	b := make([]byte, n)
	if _, err := rand.Read(b); err != nil {
		return nil, err
	}
	return b, nil
}

// NewAEAD builds a goroutine-safe AES-256-GCM cipher from a 32-byte key.
func NewAEAD(key []byte) (cipher.AEAD, error) {
	if len(key) != KeySize {
		return nil, fmt.Errorf("invalid AES-256 key size %d", len(key))
	}
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, err
	}
	return cipher.NewGCM(block)
}

// EncryptWithAEAD encrypts plaintext into `nonce(12B) || ciphertext || tag(16B)`.
func EncryptWithAEAD(gcm cipher.AEAD, plaintext, aad []byte) ([]byte, error) {
	if gcm == nil {
		return nil, errors.New("nil aead")
	}
	out := make([]byte, NonceSize, NonceSize+len(plaintext)+gcm.Overhead())
	if _, err := rand.Read(out[:NonceSize]); err != nil {
		return nil, err
	}
	return gcm.Seal(out, out[:NonceSize], plaintext, aad), nil
}

// DecryptWithAEAD decrypts `nonce(12B) || ciphertext || tag(16B)`.
func DecryptWithAEAD(gcm cipher.AEAD, frame, aad []byte) ([]byte, error) {
	if gcm == nil {
		return nil, errors.New("nil aead")
	}
	if len(frame) < NonceSize+gcm.Overhead() {
		return nil, errors.New("e2ee frame too short")
	}
	return gcm.Open(nil, frame[:NonceSize], frame[NonceSize:], aad)
}

// Encrypt encrypts plaintext with AES-256-GCM into `nonce(12B) || ciphertext || tag(16B)`.
func Encrypt(key, plaintext, aad []byte) ([]byte, error) {
	gcm, err := NewAEAD(key)
	if err != nil {
		return nil, err
	}
	return EncryptWithAEAD(gcm, plaintext, aad)
}

// Decrypt decrypts `nonce(12B) || ciphertext || tag(16B)` with AES-256-GCM.
func Decrypt(key, frame, aad []byte) ([]byte, error) {
	gcm, err := NewAEAD(key)
	if err != nil {
		return nil, err
	}
	return DecryptWithAEAD(gcm, frame, aad)
}

// FrameAAD builds canonical AAD: "modex-e2ee-v1:<deviceID>:<direction>".
func FrameAAD(deviceID, direction string) []byte {
	return []byte(DomainPrefix + ":" + strings.TrimSpace(deviceID) + ":" + direction)
}

// FrameSeqAAD builds canonical sequenced AAD: "modex-e2ee-v1:<deviceID>:<direction>:<seq>".
func FrameSeqAAD(deviceID, direction string, seq uint64) []byte {
	b := make([]byte, 0, len(DomainPrefix)+len(deviceID)+len(direction)+24)
	b = append(b, DomainPrefix...)
	b = append(b, ':')
	b = append(b, strings.TrimSpace(deviceID)...)
	b = append(b, ':')
	b = append(b, direction...)
	b = append(b, ':')
	return strconv.AppendUint(b, seq, 10)
}

// FrameBoundAAD builds request-bound AAD (bind1): "modex-e2ee-v1:<deviceID>:<direction>:<reqID>".
func FrameBoundAAD(deviceID, direction, reqID string) []byte {
	dev := strings.TrimSpace(deviceID)
	rid := strings.TrimSpace(reqID)
	b := make([]byte, 0, len(DomainPrefix)+len(dev)+len(direction)+len(rid)+3)
	b = append(b, DomainPrefix...)
	b = append(b, ':')
	b = append(b, dev...)
	b = append(b, ':')
	b = append(b, direction...)
	b = append(b, ':')
	b = append(b, rid...)
	return b
}

// FrameBoundSeqAAD builds stream-bound sequenced AAD (bind1):
// "modex-e2ee-v1:<deviceID>:<direction>:<reqID>:<seq>".
func FrameBoundSeqAAD(deviceID, direction, reqID string, seq uint64) []byte {
	dev := strings.TrimSpace(deviceID)
	rid := strings.TrimSpace(reqID)
	b := make([]byte, 0, len(DomainPrefix)+len(dev)+len(direction)+len(rid)+25)
	b = append(b, DomainPrefix...)
	b = append(b, ':')
	b = append(b, dev...)
	b = append(b, ':')
	b = append(b, direction...)
	b = append(b, ':')
	b = append(b, rid...)
	b = append(b, ':')
	return strconv.AppendUint(b, seq, 10)
}

// PairFrameAAD builds canonical AAD for pairing handshake envelopes.
func PairFrameAAD(clientPubB64, direction string) []byte {
	return []byte(PairSalt + ":" + strings.TrimSpace(clientPubB64) + ":" + direction)
}
