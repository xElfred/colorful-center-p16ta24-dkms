# colorful-center-p16ta24（内核模块）

使用REA工具将七彩虹隐星P16TA2024笔记本Windows端控制中心逆向为Control Center for Linux的项目

项目分colorful-center-p16ta24-dkms内核模块和colorful-center-p16ta24前端应用

本仓库为内核模块，安装本模块后内核切换或更新后需DKMS钩子会在新内核安装时重编

测试机型：**COLORFUL P16 TA 24**（i7-14650HX + RTX 4060）。运行于CachyOS

---

## 依赖

确定**当前内核对应的 headers** 构建工具是否安装（自行确定），确认 `dkms`是否安装：

arch：`sudo pacman -S dkms`

## 拉取仓库

```bash
git clone https://github.com/xElfred/colorful-center-p16ta24-dkms.git
cd colorful-center-p16ta24-dkms
make
```

---

## 安装（使用DKMS）

```bash
sudo make dkms-install
```

此动作将会：

1. 创建 `clevo` 组，并把调用 `sudo` 的用户加入该组；
2. 把源码装到 `/usr/src/colorful-center-p16ta24-1.0.0/`；
3. `dkms add / build / install`，模块名 `clevo_dsm`；
4. 安装 udev 规则、systemd 同步服务和卸载脚本 helper；
5.  `modprobe clevo_dsm`，使 udev 生效。

> 组变更只对新的登录会话生效
>
> 首次安装后请注销当前用户并重新登录
>
> 只有`clevo` 组成员可以写EC

清单

| 项 | 值 |
|---|---|
| DKMS 名 / 版本 | `colorful-center-p16ta24` / `1.0.0` |
| 源码 | `/usr/src/colorful-center-p16ta24-1.0.0/` |
| 模块 | `clevo_dsm.ko`（压缩内核为 `clevo_dsm.ko.zst`） |
| 设备组 | `clevo` |
| udev | `/usr/lib/udev/rules.d/70-clevo-dsm.rules` |
| systemd 同步服务 | `/usr/lib/systemd/system/clevo-dsm-sync.service` |
| helper（sync + 卸载） | `/usr/libexec/colorful-center-p16ta24/helper` |


验证：

```bash
lsmod | grep clevo_dsm
ls -l /dev/clevo_dsm
dkms status
cat /sys/module/clevo_dsm/version
```

期望：

```text
clevo_dsm ... 
crw-rw---- 1 root clevo ... /dev/clevo_dsm
colorful-center-p16ta24/1.0.0, <kernel>: installed
1.0.0
```



---

## 切换内核

DKMS 的自动构建只在**安装或更新内核包**时触发；在已经安装好的多个内核之间
切换启动不会自动触发内核包钩子
`clevo-dsm-sync.service` 会在每次开机检查当前内核：已有模块就直接加载，
缺模块则执行 `dkms install -k "$(uname -r)"`，在切换的内核上安装模块。

如果服务失败（例如当前内核没装 headers），会记录到：

```bash
journalctl -u clevo-dsm-sync.service -b
```

手动补当前内核：

```bash
sudo make dkms-rebuild
dkms status
```



---

## 卸载

```bash
sudo make dkms-uninstall
dkms status
```

会先 `modprobe -r`/`rmmod` 卸载模块，再 `dkms remove --all`，并删除
**当前版本**的 `/usr/src/colorful-center-p16ta24-1.0.0`、udev 规则、
systemd 同步服务、helper 和模块文件。

`clevo` 组会保留；如果确认没有其他用途，可删除：

```bash
sudo gpasswd -d "$USER" clevo
sudo groupdel clevo
```



---

## 声明

- 非官方实现；刷坏 EC 设置风险自负。

---

## 许可

GPL-2.0-only。见 `LICENSE`。
