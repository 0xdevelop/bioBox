//go:build !linux && !darwin

package bb_resource

import (
	"context"
	"errors"
)

func resourceLockHeld(string) (bool, error) {
	return false, errors.New("cross-process resource locks unsupported on this platform")
}

func lock(context.Context, string) (func(), error) {
	return nil, errors.New("cross-process resource locks unsupported on this platform")
}
