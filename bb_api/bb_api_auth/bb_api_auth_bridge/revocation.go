package bb_api_auth_bridge

import (
	"context"
	"fmt"
	"sync"
	"time"
)

// RevocationStore 按用户记录登出时刻。令牌 iat 早于该时刻即视为已作废。
type RevocationStore interface {
	// MarkLoggedOut 记录 userID 在 at 时刻登出；retain 是记录保留时长
	// （应 >= IdP access token 最长寿命，到期自动回收）。
	MarkLoggedOut(ctx context.Context, userID string, at time.Time, retain time.Duration) error
	// LoggedOutAt 返回该用户最近一次登出时刻；无记录返回零值。
	LoggedOutAt(ctx context.Context, userID string) (time.Time, error)
}

var currentRevocation RevocationStore

// SetupRevocation 注入吊销存储。未注入时只验签，已登出但尚未过期的令牌仍会被接受。
func SetupRevocation(store RevocationStore) {
	currentRevocation = store
}

// RevocationConfigured 报告吊销存储是否已装配，供启动期日志与自检使用。
func RevocationConfigured() bool { return currentRevocation != nil }

// Revoked 判断令牌是否已因登出作废。查询失败时拒绝；有登出记录但令牌缺 iat 时也按已吊销处理。
func Revoked(ctx context.Context, userID string, issuedAt time.Time) (bool, error) {
	if currentRevocation == nil || userID == "" {
		return false, nil
	}
	loggedOutAt, err := currentRevocation.LoggedOutAt(ctx, userID)
	if err != nil {
		return true, fmt.Errorf("revocation lookup failed: %w", err)
	}
	if loggedOutAt.IsZero() {
		return false, nil
	}
	if issuedAt.IsZero() {
		return true, nil
	}
	return issuedAt.Before(loggedOutAt), nil
}

// RevokeUserTokens 记录一次登出。由业务的登出方法在转发 IdP 成功后调用。
func RevokeUserTokens(ctx context.Context, userID string, retain time.Duration) error {
	if currentRevocation == nil || userID == "" {
		return nil
	}
	return currentRevocation.MarkLoggedOut(ctx, userID, time.Now().UTC(), retain)
}

// MemoryRevocationStore 是进程内参考实现：单实例部署与测试可用；
// 多实例部署必须换共享存储实现（如 redis），否则各实例吊销状态不一致。
type MemoryRevocationStore struct {
	mu      sync.RWMutex
	entries map[string]memoryRevocationEntry
}

type memoryRevocationEntry struct {
	loggedOutAt time.Time
	expiresAt   time.Time
}

func NewMemoryRevocationStore() *MemoryRevocationStore {
	return &MemoryRevocationStore{entries: map[string]memoryRevocationEntry{}}
}

func (s *MemoryRevocationStore) MarkLoggedOut(_ context.Context, userID string, at time.Time, retain time.Duration) error {
	if retain <= 0 {
		retain = 24 * time.Hour
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	s.entries[userID] = memoryRevocationEntry{
		loggedOutAt: at.UTC(),
		expiresAt:   time.Now().UTC().Add(retain),
	}
	return nil
}

func (s *MemoryRevocationStore) LoggedOutAt(_ context.Context, userID string) (time.Time, error) {
	s.mu.RLock()
	entry, ok := s.entries[userID]
	s.mu.RUnlock()
	if !ok {
		return time.Time{}, nil
	}
	if time.Now().UTC().After(entry.expiresAt) {
		s.mu.Lock()
		delete(s.entries, userID)
		s.mu.Unlock()
		return time.Time{}, nil
	}
	return entry.loggedOutAt, nil
}
