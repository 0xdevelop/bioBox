package bb_config

import (
	"path/filepath"

	"github.com/0xdevelop/bioBox/bb_common/bb_resource"
)

// defaultResourceConfig 生成默认关闭下载的资源配置，支持直接文件和归档成员。
func defaultResourceConfig(files []bb_resource.File) *bb_resource.Config {
	return &bb_resource.Config{
		Enabled: true,
		Download: bb_resource.Options{
			DownloadEnabled: false,
			RetryEnabled:    false,
			RetryCount:      0,
		},
		Files: files,
	}
}

func defaultProtenixResources() *bb_resource.Config {
	return defaultResourceConfig([]bb_resource.File{
		{ID: "ccd_components_file", Size: 490777362, SHA256: "bb31ae5cf6c8bc669924313077cb4231ee5ffefd3a20118cd14f3ec89f8bb6a5", URL: "https://protenix.tos-cn-beijing.volces.com/common/components.cif"},
		{ID: "ccd_components_rdkit_mol_file", Size: 142498117, SHA256: "d1cfb71f5993a3ebea7c47877022d7f597bbfbaf86e28a4770e957da6c50cd35", URL: "https://protenix.tos-cn-beijing.volces.com/common/components.cif.rdkit_mol.pkl"},
		{ID: "pdb_cluster_file", Size: 21699572, SHA256: "1ab4af905e75b382eda8dec59917dc3608bee0729e36b9e71baf860bbe86850c", URL: "https://protenix.tos-cn-beijing.volces.com/common/clusters-by-entity-40.txt"},
		{ID: "obsolete_release_data_csv", Size: 134716, SHA256: "a4f3f63ac5d7eebd78b07995cc669b9eccd6f5d8813c9492c9df02868893cf33", URL: "https://protenix.tos-cn-beijing.volces.com/common/obsolete_release_date.csv"},
		{ID: "model", Size: 1475950125, SHA256: "2b7d5a8b30494514fc47fd2271a16260528cdba170ba09cc112fdecd8f85ec04", URL: "https://protenix.tos-cn-beijing.volces.com/checkpoint/protenix_base_default_v1.0.0.pt"},
	})
}

func bbConfigPXDesignAF2Files() [2]bb_resource.File {
	model := bb_resource.TarSource{
		URL:    "https://storage.googleapis.com/alphafold/alphafold_params_2022-12-06.tar?generation=1670353726160664",
		SHA256: "36d4b0220f3c735f3296d301152b738c9776d16981d054845a68a1370b26cfe3",
		Size:   5587968000,
		Entry:  "params_model_1.npz",
	}
	ptm := model
	ptm.Entry = "params_model_1_ptm.npz"
	return [2]bb_resource.File{
		{ID: "af2_model_1", Size: 373069562, SHA256: "f95e453e6a290ddf317ba1c9698d53fa110cf007ea979b0eae43e6ad38b4e364", Archive: &model},
		{ID: "af2_model_1_ptm", Size: 373103340, SHA256: "5e564f79af5bcd54ccef6e2a6bb0ff01015d01650ebc41d4575e35f0de9ecc84", Archive: &ptm},
	}
}

func defaultPXDesignResources() *bb_resource.Config {
	af2 := bbConfigPXDesignAF2Files()
	return defaultResourceConfig([]bb_resource.File{
		{ID: "ccd_components_file", Size: 427767290, SHA256: "7240b17369ccfbbcc86e2d02dc8c9db59f46c32e0420f58889c6c121c60bfef0", URL: "https://pxdesign.tos-cn-beijing.volces.com/release_data/components.v20240608.cif"},
		{ID: "ccd_components_rdkit_mol_file", Size: 125903802, SHA256: "2d6caced2d26c62015115a1d0a50f4106755a300e0c2a2d2b5c101c9038dcbcd", URL: "https://pxdesign.tos-cn-beijing.volces.com/release_data/components.v20240608.cif.rdkit_mol.pkl"},
		{ID: "pdb_cluster_file", Size: 21699572, SHA256: "1ab4af905e75b382eda8dec59917dc3608bee0729e36b9e71baf860bbe86850c", URL: "https://pxdesign.tos-cn-beijing.volces.com/release_data/clusters-by-entity-40.txt"},
		{ID: "model", Size: 556554618, SHA256: "b075867bae942dc0c6487173736922b0e2913308c1ba542d227418b6e176478d", URL: "https://pxdesign.tos-cn-beijing.volces.com/release_model/pxdesign_v0.1.0.pt"},
		{ID: "protenix_base_default_v0.5.0.pt", Size: 1474265486, SHA256: "9ea20b0aba42f2256711da1d0cd081510a4b291e64375bff6b70ced70b87a5f1", URL: "https://pxdesign.tos-cn-beijing.volces.com/release_model/protenix_base_default_v0.5.0.pt"},
		{ID: "protenix_mini_default_v0.5.0.pt", Size: 537049294, SHA256: "3803340c5d9958c038e799ddd2b53b532db21855f261592ad455a5f003791f81", URL: "https://pxdesign.tos-cn-beijing.volces.com/release_model/protenix_mini_default_v0.5.0.pt"},
		{ID: "protenix_mini_tmpl_v0.5.0.pt", Size: 537487513, SHA256: "221ca4da769e36ea0e2fa1fa82c46f6ca3a00bc7a1eff8ec0e3ddc02ed830474", URL: "https://pxdesign.tos-cn-beijing.volces.com/release_model/protenix_mini_tmpl_v0.5.0.pt"},
		af2[0], af2[1],
		{ID: "mpnn_ca", Size: 6624011, SHA256: "f28f40170e21858c5ff31ef50b6e63414ff76dc331b19f85aa8586a12031744a", URL: "https://raw.githubusercontent.com/dauparas/ProteinMPNN/8907e6671bfbfc92303b5f79c4b5e6ce47cdef57/ca_model_weights/v_48_020.pt"},
		{ID: "mpnn_bb", Size: 6681301, SHA256: "c9cb4a671d79604111231f8dbfc7c590e06f1197453b7a6854ac6661a642f5bd", URL: "https://raw.githubusercontent.com/dauparas/ProteinMPNN/8907e6671bfbfc92303b5f79c4b5e6ce47cdef57/vanilla_model_weights/v_48_020.pt"},
	})
}

// bbConfigApplyPXDesignArchiveSources 为 v0.0.24 遗留的原装 AF2 条目补来源，仅修改加载后的配置。
func bbConfigApplyPXDesignArchiveSources(cli *CLIConfig) {
	if cli == nil || cli.PXDesign == nil || cli.PXDesign.Resources == nil || filepath.Base(cli.PXDesign.Binary) != "pxdesign-run" {
		return
	}
	files := cli.PXDesign.Resources.Files
	for _, stock := range bbConfigPXDesignAF2Files() {
		legacy := stock
		legacy.Archive = nil
		for i, file := range files {
			if file == legacy {
				files[i].Archive = stock.Archive
			}
		}
	}
}
