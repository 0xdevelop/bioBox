package bb_storage

import (
	"errors"
	"time"

	"github.com/0xdevelop/bioBox/bb_storage/bb_storage_config"
	"github.com/0xdevelop/xjbBox/xjb_orm/xjb_orm_mysql"
)

func openMysql(cfg *bb_storage_config.StorageMysqlConfig) error {
	if cfg == nil {
		return errors.New("storage_mysql is not configured")
	}
	opened, err := xjb_orm_mysql.New(cfg.XJBORMMysqlConfig)
	if err != nil {
		return err
	}
	opened.MysqlDB.Config.NowFunc = func() time.Time { return time.Now().UTC() }
	globalMysql = opened
	return nil
}
