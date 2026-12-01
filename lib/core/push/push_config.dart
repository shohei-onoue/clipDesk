/// Web プッシュ通知の公開鍵（VAPID）。公開してよい値で、秘密の鍵は Firebase が持つ。
/// Firebase コンソール → プロジェクトの設定 → Cloud Messaging →「ウェブ プッシュ証明書」の
/// 鍵ペアを貼り付ける。空のあいだは、通知の登録の案内を出さない。
const String webPushPublicKey = '';
