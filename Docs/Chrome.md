# Nibble 浏览器扩展

扩展默认提供两个入口。右键点击 HTTP(S) 链接，选「用 Nibble 下载」，链接会直接进入本机队列。点击工具栏里的 Nibble 图标，可看进度、暂停状态和速度，也可以打开应用。普通点击和浏览器原有下载行为保持不变。

## 在 Mac 上安装

1. 退出正在运行的 Nibble。下载与应用版本一致的 [Source code (zip)](https://github.com/cccccrzzzz/Luodian/releases/latest)，解压到可长期保留的位置。扩展会从这里加载。原生连接程序需要系统的 Swift 编译器，可通过 Xcode 命令行工具提供。
2. 在解压后的源码根目录运行以下命令。脚本会为当前用户注册 [Chrome Native Messaging](https://developer.chrome.com/docs/extensions/develop/concepts/native-messaging) 连接，无需管理员权限。通过 Homebrew 或 ZIP 安装的应用可直接使用，无需重新构建。

   ```sh
   NIBBLE_APP_PATH=/Applications/Nibble.app bash Scripts/browser.sh install chrome
   ```

   如果应用装在别处，请把路径换成对应绝对路径。开发者使用项目根目录构建的 `Nibble.app` 时可以省略 `NIBBLE_APP_PATH`。

3. 打开 Chrome 的 `chrome://extensions`，开启开发者模式，点击「加载已解压的扩展程序」，选择脚本打印的 [Browser/Chrome](../Browser/Chrome) 目录。不要选择上一级目录。
4. 点工具栏扩展图标。看到「Nibble 尚未运行」时，可以用「打开应用」启动。右键发送直链也可以启动应用。如果提示找不到连接，确认选择了正确的浏览器，并退出后重新打开 Nibble。

扩展只允许固定 ID `algiahdmicglfchgckhoahhphmlopaoe` 连接。项目或应用移位后重新运行安装命令。更新扩展源文件后，请在扩展管理页点「重新加载」。更新本机连接时重新执行安装命令。

### 其他 Chromium 浏览器

脚本也接受 `chromium`、`dia` 或用户数据根目录的绝对路径。后者是包含浏览器各配置文件的目录，不要传入单个 `Default` 目录。浏览器需要支持 Manifest V3、未打包扩展和 Native Messaging。Dia 和 ego lite 的扩展安装及本机连接尚未实机验证。

## 可选的大文件接管

在扩展弹窗中启用「自动接管大文件」时，Chrome 会单独请求[下载管理权限](https://developer.chrome.com/docs/extensions/reference/api/downloads)。初始阈值为 100 MiB，可以调整。关闭该选项会移除阈值并请求撤回下载权限。

- 仅考虑浏览器标记为安全、大小已知且达到阈值的进行中下载。跳过隐身、暂停、其他扩展发起的下载和明显的重定向或 HTML 页面。
- 接管前发一个无 Cookie、无浏览器凭据的 HEAD 请求，要求响应成功且大小一致。无法确认时留在浏览器。通过预检后先暂停浏览器任务，再让 Nibble 将链接写入队列。只有收到新增成功的确认才取消原下载，未确认时尝试恢复浏览器任务。
- 预检无法保证服务器的 GET 始终有效。需要登录、由表单触发、临时令牌或只允许请求一次的下载，建议保留在浏览器中。扩展不会把浏览器已下载的部分转给 Nibble。若工具栏出现叹号，请查看扩展提示和浏览器下载列表。
- 手动右键发送用于直链，不做上述自动接管预检。扩展不获取 Cookie、历史记录或网页内容。链接本身可能携带临时令牌，未完成的任务沿用应用原有的[存储规则](../README.md#文件与隐私)。

## 资源和卸载

浏览器只在发消息或打开弹窗时运行辅助程序。弹窗开启时按需刷新，最多显示八条未完成任务。传回的状态不含源链接、目录路径或完成历史。Nibble 通过当前用户的本地消息端口收发数据，不监听网络端口。未安装连接时不创建消息端口。

从浏览器删除扩展，再用相同的目标参数移除注册并重新启动 Nibble。

```sh
./Scripts/browser.sh remove chrome
```

脚本只移除该浏览器的连接。最后一个连接移除后，还会清理 `~/Library/Application Support/Luodian/Browser` 下由脚本安装的辅助程序和配置。保留下载记录、未完成文件和偏好设置。

## 自测范围

执行 `./Scripts/test-browser.sh` 可检查扩展清单、ID、[链接右键菜单](https://developer.chrome.com/docs/extensions/reference/api/contextMenus)、权限切换与接管异常路径，安装和移除流程在临时目录运行。测试用真实 Swift 辅助进程、消息端口和回环 HTTP 服务核对下载内容与状态。浏览器事件由测试代码模拟，不会自动为你安装扩展或授予下载权限。
