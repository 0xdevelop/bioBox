package bb_resource

// Config 与传输无关。缺文件时必须由本地 CLI/前端给出明确确认，不能靠守护进程隐式提问。
type Config struct {
	Enabled  bool    `json:"enabled" yaml:"enabled" toml:"enabled"`
	Files    []File  `json:"files" yaml:"files" toml:"files"`
	Download Options `json:"download" yaml:"download" toml:"download"`
}
