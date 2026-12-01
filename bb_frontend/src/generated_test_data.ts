// 由 gen_frontend_test_data.go 从 example_files 的真实输入文件生成。不要手改。
export const protenixDefaultFile = {
  name: "test_data_protenix.json",
  text: "[\n    {\n        \"name\": \"user_test\",\n        \"covalent_bonds\": [],\n        \"sequences\": [\n            {\n                \"proteinChain\": {\n                    \"count\": 1,\n                    \"sequence\": \"MAQGSHQIDFQVLHDLRQKFPEVPEVVVSRCMLQNNNNLDACCAVLSQESTRYLYGEGDLNFSDDSGISGLRNHMTSLNLDLQSQNIYHHGREGSRMNGSRTLTHSISDGQLQGGQSNSELFQQEPQTAPAQVPQGFNVFGMSSSSGASNSAPHLGFHLGSKGTSSLSQQTPRFNPIMVTLAPNIQTGRNTPTSLHIHGVPPPVLNSPQGNSIYIRPYITTPGGTTRQTQQHSGWVSQFNPMNPQQVYQPSQPGPWTTCPASNPLSHTSSQQPNQQGHQTSHVYMPISSPTTSQPPTIHSSGSSQSSAHSQYNIQNISTGPRKNQIEIKLEPPQRNNSSKLRSSGPRTSSTSSSVNSQTLNRNQPTVYIAASPPNTDELMSRSQPKVYISANAATGDEQVMRNQPTLFISTNSGASAASRNMSGQVSMGPAFIHHHPPKSRAIGNNSATSPRVVVTQPNTKYTFKITVSPNKPPAVSPGVVSPTFELTNLLNHPDHYVETENIQHLTDPTLAHVDRISETRKLSMGSDDAAYTQALLVHQKARMERLQRELEIQKKKLDKLKSEVNEMENNLTRRRLKRSNSISQIPSLEEMQQLRSCNRQLQIDIDCLTKEIDLFQARGPHFNPSAIHNFYDNIGFVGPVPPKPKDQRSIIKTPKTQDTEDDEGAQWNCTACTFLNHPALIRCEQCEMPRHF\",\n                    \"modifications\": []\n                }\n            }\n        ]\n    }\n]",
};

export const pxdesignDefaultFile = {
  name: "test_data_pxdesign.json",
  text: "[\n  {\n    \"name\": \"PDL1_quick_start\",\n    \"condition\": {\n      \"structure_file\": \"./examples/5o45.cif\",\n      \"filter\": {\n        \"chain_id\": [\"A\"],\n        \"crop\": {\n          \"A\": \"1-116\"\n        }\n      },\n      \"msa\": {\n        \"A\": {\n          \"precomputed_msa_dir\": \"./examples/msa/PDL1/0\",\n          \"pairing_db\": \"uniref100\"\n        }\n      }\n    },\n    \"hotspot\": {\n      \"A\": [40, 99, 107]\n    },\n    \"generation\": [\n      {\n        \"type\": \"protein\",\n        \"length\": 80,\n        \"count\": 1\n      }\n    ]\n  }\n]\n",
};

