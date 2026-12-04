package bb_config

import (
	"github.com/0xdevelop/bioBox/bb_common/bb_app_path"
	"github.com/0xdevelop/bioBox/bb_common/bb_resource"
	"github.com/0xdevelop/bioBox/bb_runtime_resource"
	"os"
	"path/filepath"
	"strings"
)

// ResourceSession is the explicit bind used by the resource CLI and other
// composition callers. Root is the product/install prefix (config and
// resource_state). EnvFiles maps "protenix" / "pxdesign" to an already-
// substituted runtime env file. Empty fields fall back to ExecutableDir and
// the historical <runtime>/conf/<kind>.env guess.
type ResourceSession struct {
	Root     string
	EnvFiles map[string]string
}

func ConfiguredResourceSets() map[string]*bb_resource.Config {
	sets, errs := BindResourceSets(ResourceSession{})
	if sets == nil {
		return nil
	}
	for id, err := range errs {
		if err != nil {
			sets[id] = nil
		}
	}
	return sets
}

func BindResourceSets(sess ResourceSession) (map[string]*bb_resource.Config, map[string]error) {
	sets := map[string]*bb_resource.Config{}
	errs := map[string]error{}
	if GlobalConfig == nil || GlobalConfig.CliCfg == nil {
		return sets, errs
	}
	c := GlobalConfig.CliCfg
	if c.Protenix != nil {
		sets["protenix.v1"] = c.Protenix.Resources
		for version, runtime := range c.Protenix.VersionRuntimes {
			if runtime == nil {
				continue
			}
			r := runtime.Resources
			if r == nil {
				r = c.Protenix.Resources
			}
			sets["protenix."+version] = r
		}
	}
	if c.PXDesign != nil {
		sets["pxdesign.preview"] = c.PXDesign.Resources
	}
	root := sess.Root
	if root == "" {
		var err error
		root, err = bb_app_path.ExecutableDir()
		if err != nil {
			return nil, map[string]error{"": err}
		}
	}
	for id, r := range sets {
		var binary string
		var extra map[string]string
		kind := "protenix"
		if id == "pxdesign.preview" {
			kind = "pxdesign"
			binary = c.PXDesign.Binary
			extra = c.PXDesign.ExtraEnv
		} else {
			binary = c.Protenix.Binary
			extra = c.Protenix.ExtraEnv
			version := strings.TrimPrefix(id, "protenix.")
			if rt := c.Protenix.VersionRuntimes[version]; rt != nil {
				binary = rt.Binary
				if rt.ExtraEnv != nil {
					extra = rt.ExtraEnv
				}
			}
			if version != "v1" && filepath.Base(binary) == "protenix-run" {
				sets[id] = nil
				continue
			}
		}
		bind := bb_runtime_resource.Bind{}
		if sess.EnvFiles != nil {
			bind.EnvFile = sess.EnvFiles[kind]
		}
		if bind.EnvFile == "" {
			// Default env is a function of the session root, not the coordinator
			// binary directory. That lets install/runtime pass only --root.
			candidate := filepath.Join(root, "runtime", kind, "conf", kind+".env")
			if _, statErr := os.Stat(candidate); statErr == nil {
				bind.EnvFile = candidate
			}
		}
		compiled, err := bb_runtime_resource.CompileWith(kind, binary, root, extra, r, bind)
		if err != nil {
			sets[id] = nil
			errs[id] = err
		} else {
			sets[id] = compiled
		}
	}
	return sets, errs
}

// VerifyResourceRuntime is used only by the official wrapper's read-only verify.
func VerifyResourceRuntime(id string) error {
	return VerifyResourceRuntimeAt(id, "")
}

func VerifyResourceRuntimeAt(id, root string) error {
	if GlobalConfig == nil || GlobalConfig.CliCfg == nil {
		return bb_resource.ErrSetUnavailable
	}
	c := GlobalConfig.CliCfg
	kind := "protenix"
	var binary string
	switch id {
	case "protenix.v1":
		if c.Protenix == nil {
			return bb_resource.ErrSetUnavailable
		}
		binary = c.Protenix.Binary
		if rt := c.Protenix.VersionRuntimes["v1"]; rt != nil {
			binary = rt.Binary
		}
	case "pxdesign.preview":
		kind = "pxdesign"
		if c.PXDesign == nil {
			return bb_resource.ErrSetUnavailable
		}
		binary = c.PXDesign.Binary
	default:
		return bb_runtime_resource.ErrUnsupported
	}
	var err error
	if root, err = resourceRootOrExecutable(root); err != nil {
		return err
	}
	return bb_runtime_resource.ValidateInstalled(kind, binary, root)
}

func VerifyResourceRuntimeBinding(id, path string) error {
	return VerifyResourceRuntimeBindingAt(id, path, "")
}

func VerifyResourceRuntimeBindingAt(id, path, root string) error {
	if GlobalConfig == nil || GlobalConfig.CliCfg == nil {
		return bb_resource.ErrSetUnavailable
	}
	c := GlobalConfig.CliCfg
	var binary string
	switch id {
	case "protenix.v1":
		if c.Protenix == nil {
			return bb_resource.ErrSetUnavailable
		}
		binary = c.Protenix.Binary
		if rt := c.Protenix.VersionRuntimes["v1"]; rt != nil {
			binary = rt.Binary
		}
	case "pxdesign.preview":
		if c.PXDesign == nil {
			return bb_resource.ErrSetUnavailable
		}
		binary = c.PXDesign.Binary
	default:
		return bb_runtime_resource.ErrUnsupported
	}
	var err error
	if root, err = resourceRootOrExecutable(root); err != nil {
		return err
	}
	expected, err := bb_resource.CanonicalPath(root, binary)
	if err != nil {
		return err
	}
	actual, err := bb_resource.CanonicalPath(root, path)
	if err != nil {
		return err
	}
	if actual != expected {
		return bb_runtime_resource.ErrUnsupported
	}
	return nil
}

func resourceRootOrExecutable(root string) (string, error) {
	if root != "" {
		return root, nil
	}
	return bb_app_path.ExecutableDir()
}
