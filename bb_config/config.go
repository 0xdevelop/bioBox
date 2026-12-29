package bb_config

import (
	"crypto/rand"
	"encoding/hex"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"reflect"
	"strings"

	"github.com/0xdevelop/bioBox/bb_api/bb_api_auth/bb_api_auth_config"
	"github.com/0xdevelop/bioBox/bb_api/bb_api_config"
	"github.com/0xdevelop/bioBox/bb_api/bb_api_grpc/bb_api_config_grpc"
	"github.com/0xdevelop/bioBox/bb_api/bb_api_jsonRPC/bb_api_config_jsonRPC"
	"github.com/0xdevelop/bioBox/bb_api/bb_api_mcp/bb_api_config_mcp"
	"github.com/0xdevelop/bioBox/bb_api/bb_api_websocket/bb_api_config_websocket"
	"github.com/0xdevelop/bioBox/bb_frontend/bb_frontend_config"
	"github.com/0xdevelop/bioBox/bb_policy/bb_policy_config"
	"github.com/0xdevelop/bioBox/bb_storage/bb_storage_config"
	"github.com/0xdevelop/xjbBox"
	"github.com/0xdevelop/xjbBox/xjb_log"
	"github.com/goccy/go-json"
	"github.com/goccy/go-yaml"
	"github.com/pelletier/go-toml/v2"

	"github.com/0xdevelop/bioBox/bb_common/bb_app_path"
)

const (
	ProjectName             = "bioBox"
	ProjectVersion          = "v0.0.26"
	ProjectBundleID         = "com.bioBox.bioBox"
	OnlineUpdateUpstreamURL = "https://github.com/0xdevelop/bioBox/releases/latest/download/bioBox_linux_{arch}_release_{version}.zip"
	// DefaultSessionIssuer / DefaultSessionAudience preserve JWT compatibility with published v0.0.3 clients.
	DefaultSessionIssuer   = "protenix_service"
	DefaultSessionAudience = "protenix_service"
	apiPortDefault         = 17168
)

var (
	GlobalConfig *FileConfig
	HardSN       string
)

type TestUIConfig struct {
	Enabled     *bool  `yaml:"enabled,omitempty" json:"enabled,omitempty" toml:"enabled,omitempty" comment:"是否提供调试台；缺省非 release 开、release 关；显式 true/false 覆盖缺省"`
	BindAddress string `yaml:"bind_address" json:"bind_address" toml:"bind_address" comment:"监听地址（必填）：127.0.0.1 仅本机；0.0.0.0 对外"`
	Port        int    `yaml:"port" json:"port" toml:"port"`
}

// TestUIEnabled 报告是否监听调试台。enabled 缺席时非 release 为开、release 为关；显式值覆盖该缺省。
func TestUIEnabled() bool {
	if GlobalConfig != nil && GlobalConfig.TestUICfg != nil && GlobalConfig.TestUICfg.Enabled != nil {
		return *GlobalConfig.TestUICfg.Enabled
	}
	return testUIEnabledDefault()
}

// FrontendEnabled 报告是否监听前端静态页。enabled 缺席时为开；显式值覆盖该缺省。
func FrontendEnabled() bool {
	if GlobalConfig == nil {
		return true
	}
	return bb_frontend_config.FrontendPageEnabled(GlobalConfig.FrontendCfg)
}

func testUIEnabledDefault() bool {
	return CurrentApp == nil || CurrentApp.CurrentRunMode != xjbBox.RunModeRelease
}

func configBool(v bool) *bool {
	return &v
}

type OnlineUpdateConfig struct {
	Auto        bool   `yaml:"auto" json:"auto" toml:"auto" comment:"保留兼容，不再用于启动时自动升级；请用命令 update"`
	UpdateType  string `yaml:"update_type" json:"update_type" toml:"update_type" comment:"取包方式，目前为 github-release"`
	UpstreamURL string `yaml:"upstream_url" json:"upstream_url" toml:"upstream_url" comment:"latest release 包地址；{version} 用 latest 标签替换，有 {arch} 时用本机架构替换"`
}

type FileConfig struct {
	StorageCfg  *bb_storage_config.StorageConfig     `yaml:"storage_cfg" json:"storage_cfg" toml:"storage_cfg" comment:"存储"`
	LegacyMysql *bb_storage_config.LegacyMysqlConfig `yaml:"mysql_cfg" json:"mysql_cfg" toml:"mysql_cfg"`
	ApiCfg      *bb_api_config.ApiConfig             `toml:"api_cfg" yaml:"api_cfg" json:"api_cfg" comment:"API configurations"`
	FrontendCfg *bb_frontend_config.FrontendConfig   `yaml:"frontend_cfg" json:"frontend_cfg" toml:"frontend_cfg" comment:"前端页面服务配置"`
	TestUICfg   *TestUIConfig                        `yaml:"test_ui_cfg" json:"test_ui_cfg" toml:"test_ui_cfg" comment:"开发测试台"`
	AuthCfg     *bb_api_auth_config.AuthConfig       `yaml:"auth_cfg" json:"auth_cfg" toml:"auth_cfg" comment:"Auth configurations"`
	PolicyCfg   *bb_policy_config.PolicyConfig       `yaml:"policy_cfg" json:"policy_cfg" toml:"policy_cfg" comment:"Policy scheduling configurations"`
	CliCfg      *CLIConfig                           `yaml:"cli_cfg" json:"cli_cfg" toml:"cli_cfg" comment:"两个套件分别配置本机命令，host 均须留空。"`
	UpdateCfg   *OnlineUpdateConfig                  `yaml:"update" json:"update" toml:"update" comment:"在线升级。用命令 update/rollback；不自动升级"`
}

func buildYAMLCommentMap(cfg interface{}, parentPath string) yaml.CommentMap {
	commentMap := yaml.CommentMap{}
	val := reflect.ValueOf(cfg)

	// 处理指针类型
	if val.Kind() == reflect.Ptr {
		if val.IsNil() {
			if parentPath != "" { // 只处理嵌套的nil指针
				val = reflect.New(val.Type().Elem())
			} else {
				return commentMap
			}
		}
		val = val.Elem()
	}

	if val.Kind() != reflect.Struct {
		return commentMap
	}

	typ := val.Type()
	for i := 0; i < typ.NumField(); i++ {
		field := typ.Field(i)

		if !field.IsExported() {
			continue
		}

		// 解析yaml tag
		yamlTag := field.Tag.Get("yaml")
		if yamlTag == "-" {
			continue
		}
		if yamlTag == "" {
			yamlTag = strings.ToLower(field.Name)
		} else if commaIdx := strings.Index(yamlTag, ","); commaIdx != -1 {
			yamlTag = yamlTag[:commaIdx]
		}

		// 修复路径：确保以$开头
		currentPath := parentPath
		if currentPath == "" {
			currentPath = "$." + yamlTag // 根路径
		} else {
			currentPath += "." + yamlTag // 嵌套路径
		}

		// 处理注释
		if comment, ok := field.Tag.Lookup("comment"); ok && comment != "" {
			commentLines := strings.Split(comment, "\n")
			comments := make([]string, 0, len(commentLines))
			for _, line := range commentLines {
				if line != "" {
					comments = append(comments, " "+line)
				}
			}
			// Empty slices/maps encode as `[]` / `{}`. A line comment on those nodes
			// can be written as `key # comment: []`, which is not valid YAML.
			position := yaml.CommentLinePosition
			switch field.Type.Kind() {
			case reflect.Slice, reflect.Map:
				position = yaml.CommentHeadPosition
			}
			commentMap[currentPath] = []*yaml.Comment{
				{
					Texts:    comments,
					Position: position,
				},
			}
		}

		// 递归处理嵌套字段
		fieldVal := val.Field(i)
		if !fieldVal.CanInterface() {
			continue
		}

		var nested interface{}
		switch field.Type.Kind() {
		case reflect.Ptr:
			if fieldVal.IsNil() {
				continue
			}
			nested = fieldVal.Interface()
		case reflect.Struct:
			nested = fieldVal.Interface()
		case reflect.Slice:
			if fieldVal.Len() > 0 {
				nested = fieldVal.Index(0).Interface()
			} else if field.Type.Elem().Kind() == reflect.Ptr {
				nested = reflect.New(field.Type.Elem().Elem()).Interface()
			} else {
				nested = reflect.New(field.Type.Elem()).Interface()
			}
		case reflect.Map:
			if fieldVal.Len() > 0 {
				iter := fieldVal.MapRange()
				iter.Next()
				nested = iter.Value().Interface()
			} else {
				nested = reflect.New(field.Type.Elem()).Interface()
			}
		default:
			continue
		}

		nestedComments := buildYAMLCommentMap(nested, currentPath)
		for k, v := range nestedComments {
			commentMap[k] = v
		}
	}
	return commentMap
}

func LoadConfig(file string) error {
	// Decode a fresh snapshot: omitted email/mode fields must not inherit a previous file's delivery route.
	loadedConfig := &FileConfig{}

	buf, err := os.ReadFile(file)
	if err != nil {
		return err
	}

	ext := strings.ToLower(filepath.Ext(file))
	if err := validateAuthDeliveryDocument(buf, ext); err != nil {
		return err
	}
	var decodeErr error
	switch ext {
	case ".yaml", ".yml":
		decodeErr = yaml.Unmarshal(buf, loadedConfig)
	case ".json":
		decodeErr = json.Unmarshal(buf, loadedConfig)
	case ".toml":
		decodeErr = toml.Unmarshal(buf, loadedConfig)
	default:
		if decodeErr = yaml.Unmarshal(buf, loadedConfig); decodeErr != nil {
			if decodeErr = toml.Unmarshal(buf, loadedConfig); decodeErr != nil {
				decodeErr = json.Unmarshal(buf, loadedConfig)
			}
		}
	}
	if decodeErr != nil {
		return decodeErr
	}
	loadedConfig.StorageCfg, err = bb_storage_config.Apply(loadedConfig.StorageCfg, loadedConfig.LegacyMysql)
	if err != nil {
		return err
	}
	if err := loadedConfig.FrontendCfg.Validate(); err != nil {
		return err
	}
	if err := loadedConfig.PolicyCfg.Validate(); err != nil {
		return err
	}
	if err := loadedConfig.CliCfg.Validate(); err != nil {
		return err
	}
	bbConfigApplyPXDesignArchiveSources(loadedConfig.CliCfg)
	if err := bb_api_auth_config.ValidateVerificationAliases(loadedConfig.AuthCfg); err != nil {
		return err
	}
	if err := bb_api_auth_config.ValidateEmailSelection(loadedConfig.AuthCfg); err != nil {
		return err
	}
	if CurrentApp != nil {
		root, pathErr := bb_app_path.ExecutableDir()
		if pathErr != nil {
			return pathErr
		}
		if loadedConfig.StorageCfg != nil && loadedConfig.StorageCfg.Sqlite != nil {
			sqlite := loadedConfig.StorageCfg.Sqlite
			sqlite.DBFilePath, pathErr = bb_app_path.Resolve(root, sqlite.DBFilePath)
			if pathErr != nil {
				return pathErr
			}
		}
		if loadedConfig.CliCfg != nil {
			if loadedConfig.CliCfg.WorkRoot == "" {
				loadedConfig.CliCfg.WorkRoot = "data/cli_jobs"
			}
			loadedConfig.CliCfg.WorkRoot, pathErr = bb_app_path.Resolve(root, loadedConfig.CliCfg.WorkRoot)
			if pathErr != nil {
				return pathErr
			}
			for _, binary := range []*CLIBinaryConfig{loadedConfig.CliCfg.Protenix, loadedConfig.CliCfg.PXDesign} {
				if binary == nil {
					continue
				}
				binary.Binary, pathErr = bb_app_path.Resolve(root, binary.Binary)
				if pathErr != nil {
					return pathErr
				}
				for _, runtime := range binary.VersionRuntimes {
					if runtime != nil {
						runtime.Binary, pathErr = bb_app_path.Resolve(root, runtime.Binary)
						if pathErr != nil {
							return pathErr
						}
					}
				}
			}
		}
	}
	GlobalConfig = loadedConfig
	bb_api_auth_config.CurrentCfgAuth = loadedConfig.AuthCfg
	bb_policy_config.CurrentCfgPolicy = loadedConfig.PolicyCfg
	return nil
}

func SaveConfig(file string, content *FileConfig) error {
	if file == "" {
		file = CurrentApp.AppConfigFilePath
	}
	// 写入默认配置文件内容
	var err error
	var buf []byte
	// 根据文件扩展名决定使用哪种解析方式
	ext := strings.ToLower(filepath.Ext(file))
	switch ext {
	case ".yaml", ".yml":
		buf, err = yaml.MarshalWithOptions(content, yaml.WithComment(buildYAMLCommentMap(content, "")))
	case ".json":
		buf, err = json.MarshalIndent(content, "", "    ")
	case ".toml":
		buf, err = toml.Marshal(content)
	default:
		// 未知扩展名 → 优先 yaml，回退 toml，最后 json
		buf, err = yaml.MarshalWithOptions(content, yaml.WithComment(buildYAMLCommentMap(content, "")))
		if err != nil {
			if buf2, err2 := toml.Marshal(content); err2 == nil {
				buf, err = buf2, nil
			} else {
				buf, err = json.MarshalIndent(content, "", "    ")
			}
		}
	}

	if err != nil {
		return fmt.Errorf("无法编码配置文件 [%s]: %w", file, err)
	}
	if ext == ".yaml" || ext == ".yml" || ext == "" {
		if err = yaml.Unmarshal(buf, &FileConfig{}); err != nil {
			return fmt.Errorf("无法编码配置文件 [%s]: 生成的 YAML 无法再解析: %w", file, err)
		}
	}
	err = os.WriteFile(file, buf, 0755)
	if err != nil {
		return errors.New(fmt.Sprintf("无法写入配置文件 [%s]: %s", file, err.Error()))
	}

	return nil
}

func newAuthSecret() (string, error) {
	buf := make([]byte, 32)
	if _, err := rand.Read(buf); err != nil {
		return "", fmt.Errorf("generate auth secret: %w", err)
	}
	return hex.EncodeToString(buf), nil
}

// fillGeneratedAuthSecrets writes per-install jwt/code-hash secrets so a
// first-run default config can create sessions without hand-editing yaml.
// Existing non-empty files are never rewritten by EnsureConfigFile.
func fillGeneratedAuthSecrets(cfg *FileConfig) error {
	if cfg == nil || cfg.AuthCfg == nil {
		return errors.New("auth config is missing")
	}
	if cfg.AuthCfg.Verification != nil && len(cfg.AuthCfg.Verification.CodeHashSecret) < 32 {
		secret, err := newAuthSecret()
		if err != nil {
			return err
		}
		cfg.AuthCfg.Verification.CodeHashSecret = secret
	}
	if cfg.AuthCfg.Session != nil && len(cfg.AuthCfg.Session.JWTSigningSecret) < 32 {
		secret, err := newAuthSecret()
		if err != nil {
			return err
		}
		cfg.AuthCfg.Session.JWTSigningSecret = secret
	}
	return nil
}

func generateDefaultConfig() *FileConfig {
	authGateEnabledDefault := true
	emailEnabledDefault := false
	sendIntervalDefault := 60
	// 生成的缺省配置只监听本机；对外部署由运维改成 0.0.0.0，不在代码里兜底。
	bindLocal := "127.0.0.1"
	fileCfg := &FileConfig{
		StorageCfg: bb_storage_config.Default("./data/bioBox.db"),
		FrontendCfg: &bb_frontend_config.FrontendConfig{
			Enabled:     configBool(true),
			BindAddress: bindLocal,
			Port:        apiPortDefault + 5,
		},
		TestUICfg: &TestUIConfig{
			BindAddress: bindLocal,
			Port:        apiPortDefault + 2,
		},
		ApiCfg: &bb_api_config.ApiConfig{
			APICfgJsonRPC: &bb_api_config_jsonRPC.APIConfigJsonRPC{
				Enabled:           true,
				BindAddress:       bindLocal,
				Port:              apiPortDefault,
				EncryptionEnabled: false,
			},
			APICfgMCP: &bb_api_config_mcp.APIConfigMCP{
				Enabled:          true,
				BindAddress:      bindLocal,
				Port:             apiPortDefault + 1,
				MCPTransportType: bb_api_config_mcp.MCPTransportTypeStreamableHTTP,
			},
			APICfgWebSocket: &bb_api_config_websocket.APIConfigWebSocket{
				Enabled:     true,
				BindAddress: bindLocal,
				Port:        apiPortDefault + 3,
				AllowedOrigins: []string{
					"127.0.0.1:*",
					"localhost:*",
				},
			},
			APICfgGRPC: &bb_api_config_grpc.APIConfigGRPC{
				Enabled:     true,
				BindAddress: bindLocal,
				Port:        apiPortDefault + 4,
			},
		},
		PolicyCfg: &bb_policy_config.PolicyConfig{
			MaxWorkers:                   1,
			PolicyDuration:               "10s",
			WorkersScaller:               1,
			TaskLifecycleTimeoutEnabled:  false,
			TaskExecuteRetryLimitEnabled: false,
		},
		CliCfg: DefaultCLIConfig(),
		AuthCfg: &bb_api_auth_config.AuthConfig{
			Enabled:  &authGateEnabledDefault,
			AuthType: bb_api_auth_config.AuthTypeJWT,
			Email: &bb_api_auth_config.EmailConfig{
				Enabled:             &emailEnabledDefault,
				Provider:            bb_api_auth_config.EmailProviderResend,
				ProductName:         ProjectName,
				VerificationSubject: ProjectName + " verification code",
			},
			Verification: &bb_api_auth_config.VerificationConfig{
				CodeTTLSeconds:      10 * 60,
				MaxAttempts:         5,
				SendIntervalSeconds: &sendIntervalDefault,
				HourlySendLimit:     5,
			},
			Session: &bb_api_auth_config.SessionConfig{
				Issuer:                 DefaultSessionIssuer,
				Audience:               DefaultSessionAudience,
				AccessTokenTTLSeconds:  15 * 60,
				RefreshTokenTTLSeconds: 30 * 24 * 60 * 60,
			},
		},
		UpdateCfg: &OnlineUpdateConfig{
			Auto:        false,
			UpdateType:  "github-release",
			UpstreamURL: OnlineUpdateUpstreamURL,
		},
	}
	if err := fillGeneratedAuthSecrets(fileCfg); err != nil {
		panic(err)
	}
	// resource 命令先生成配置时尚未初始化服务，调试台开关留给服务按运行模式决定。
	if CurrentApp != nil {
		fileCfg.TestUICfg.Enabled = configBool(testUIEnabledDefault())
	}
	// 相对可执行文件目录解析，跟随安装前缀，不写死 /bioBox。
	fileCfg.CliCfg.Protenix.Binary = "./runtime/protenix/bin/protenix-run"
	fileCfg.CliCfg.PXDesign.Binary = "./runtime/pxdesign/bin/pxdesign-run"
	// DefaultCLIConfig stays resource-empty for unit tests; generated install
	// defaults include the documented 5+11 pin with download disabled.
	fileCfg.CliCfg.Protenix.Resources = defaultProtenixResources()
	fileCfg.CliCfg.PXDesign.Resources = defaultPXDesignResources()
	return fileCfg
}

// EnsureConfigFile writes generateDefaultConfig() when the file is missing or empty.
// Existing non-empty files are left unchanged.
func EnsureConfigFile(path string) error {
	if path == "" {
		return errors.New("config path is empty")
	}
	info, err := os.Stat(path)
	if err != nil && errors.Is(err, os.ErrNotExist) {
		dir := filepath.Dir(path)
		if err = os.MkdirAll(dir, 0755); err != nil {
			return fmt.Errorf("无法创建目录 [%s]: %w", dir, err)
		}
		return SaveConfig(path, generateDefaultConfig())
	}
	if err != nil {
		return fmt.Errorf("读取配置文件 [%s] 错误: %s", path, err.Error())
	}
	if info.Size() == 0 {
		return SaveConfig(path, generateDefaultConfig())
	}
	return nil
}

func SyncConfigFile(firstRunEnd func(error)) {

	if CurrentApp == nil {
		firstRunEnd(errors.New("App Not Setup "))
		return
	}

	xjb_log.LogInfof("加载配置文件 [%s]", CurrentApp.AppConfigFilePath)
	err := EnsureConfigFile(CurrentApp.AppConfigFilePath)
	if err != nil {
		firstRunEnd(err)
		return
	}

	err = LoadConfig(CurrentApp.AppConfigFilePath)

	if err != nil {
		firstRunEnd(errors.New(fmt.Sprintf("无法加载配置文件 [%s]: %s", CurrentApp.AppConfigFilePath, err.Error())))
		return
	}

}
