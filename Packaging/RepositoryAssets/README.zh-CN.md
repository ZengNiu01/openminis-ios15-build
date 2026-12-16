# 软件源图标资源

将本目录内 depictions/com.zengniu.minis.app/icon.png 以相同相对路径放入实际软件源的发布目录。新构建的软件包 control 已声明对应 HTTPS Icon 地址；源生成 Packages 时必须保留此字段。

App图标默认、深色、tinted和四份备用图标均已更新为同一双牛M设计。图标原图、生成器和预览位于assets/branding与scripts/render-minis-cow-icons.py。

本次只交付源码及源资源，没有上传软件源，没有重写历史DEB，也没有声称此URL目前已发布新图标。软件源安装列表使用HTTPS图片，只有同步发布本目录资源并刷新源索引/客户端缓存后才能显示新图标；安装后的App图标由新构建内的资源提供。
