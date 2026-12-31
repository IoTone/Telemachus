# HTTP API

Every route the server dispatches, in matching order, from the declared route table (`server/routes.rkt`). `auth` is how a route authenticates: **public** needs no credential; **bearer** a session or API token; **provision** the hosted-mode provisioning token; **superadmin** and **org-admin** the two multi-tenancy planes. The permission column says what a caller needs. A **role** permission is checked by the dispatcher before the handler runs, so the table is the enforcement and not a description of it. A **resource** permission is weighed against the particular note or document by `can?`, which also admits the OWNER and anyone holding a matching grant — so a caller whose role does not carry it may still be admitted for one object, which is what sharing is. A feature flag, when named, must be on for the team.

Path segments written `:name` are parameters; `*name` takes the rest of the path.

A machine-readable form of this same table is [openapi.json](openapi.json) (OpenAPI 3.1), generated from the same source and gated by the same drift check. **It carries no request or response schemas** — those are not declared anywhere in the source either page is generated from, so neither page can tell you what to send. What the table declares rides in `x-tmach-*` on each operation.

| Method | Path | Auth | Permission | Checked | Feature | Description |
|---|---|---|---|---|---|---|
| GET | `/` | public | — | — | — | コンソール（TMACH_HOME=beta のときはベータ申込フロー）。HTML のタイトルはインスタンスのブランディングから書き換えられます。 |
| GET | `/index.html` | public | — | — | — | コンソール |
| GET | `/login` | public | — | — | — | コンソール、まずサインイン — ベータのランディングに依存しない URL。 |
| GET | `/activate` | public | — | — | — | マジックリンク認証画面（ホストモード）のコンソール. |
| GET | `/health` | public | — | — | — | 死活確認：{ok, multitenant} のみ — バージョン、KDF、TLS の状態は GET /api/admin/status にあります。 |
| GET | `/beta-sdk.js` | public | — | — | — | Tier-B オンボーディングバンドルが読み込むブラウザ SDK（window.Telemachus.beta）。 |
| GET | `/api/openapi.json` | bearer | — | — | — | このサーバー自身のAPIをOpenAPI 3.1で返す。プラグインのルートも含む。`?tag=` で1つの領域だけを返すので、コンテキストの小さいエージェントはこれを使うとよい。 |
| GET | `/llms.txt` | bearer | — | — | — | AIエージェント向けの、このAPIの短い案内。サインインの方法、拒否の意味、よくある作業、領域の一覧を含む。 |
| GET | `/docs/*path` | public | — | — | — | APIリファレンスのページとそのファイル。ページ自体は何も含まず、閲覧者自身のセッションで説明を取得する。 |
| GET | `/console/*path` | public | — | — | — | コンソール自身のスクリプトファイル（static/console/*.js）。同一オリジンで配信されるため、コンソールの `script-src 'self'` ポリシーがインラインブロックも nonce もなしに許可する。 |
| GET | `/beta/bundle/:plugin/*path` | public | — | — | — | Tier-B オンボーディングプラグインの公開ランディングバンドル（plugins/<id>/landing/）内のファイル。見込み客がサインイン前に見るファネルです。 |
| POST | `/api/x/:plugin/bundle-ticket` | bearer | — | — | — | このプラグインの認証付きバンドル用に、短命のチケットを発行します。ブラウザでページを開けるようにするためです（issue #43）。最初の応答で、そのバンドルのパスに限定したクッキーとして設定されます。 |
| GET | `/api/x/:plugin/bundle/*path` | handler | — | — | — | 読み込まれたプラグインの認証付きバンドル（plugins/<id>/bundle/）内のファイル。ベアラートークン、または bundle-ticket が発行したチケット（?ticket= か、それが設定するクッキー）が必要で、応答が共有キャッシュに保存されることはありません。 |
| GET | `/beta/template` | public | — | — | — | Tier-C のサンドボックス化 HTML テンプレート。体験オーバーレイでローカライズされます。 |
| GET | `/api/config` | public | — | — | — | 公開インスタンス設定：ホームモード、マルチテナントフラグ、ローカライゼーションポリシー（既定ロケール、利用可能なロケール、切り替えの可否）。サインイン画面はトークンを持つ前に読み込みます。 |
| GET | `/api/branding` | public | — | — | — | タイトル、タグライン、ロゴ、テーマトークン。公開：サインイン画面が描画します。会社のホスト名では、またはその会社のサインイン済みユーザーには、会社自身のもの（TEN-2d）。 |
| PUT | `/api/branding` | bearer | `instance:manage` | role | — | インスタンスのタイトル、タグライン、テーマを設定します。不明な、不正な、または WCAG のコントラスト下限を下回るテーマトークンは、その名前を示す 400 になります。 |
| GET | `/api/retention` | bearer | `files:read` | role | — | 呼び出し元に実際に適用される保持ポリシーと、各値をどの層（インスタンス・組織・チーム）が設定したかを示す `sources`。層は常に厳しくなる方向にのみ作用します。短い保持期間が優先され、`null`（永久保持）は任意の数値に負けるため、チームは所属組織が許す期間より長くデータを保持できません。ルールが設定されていなければ何も削除されず、未設定のインスタンスは一切スイープしません。 |
| PUT | `/api/retention` | bearer | `settings:manage` | role | — | チームの保持ルールを設定します：`max_age_days`、`delete_derived_after_days`、`purge_job_payloads_after_days`。それぞれ日数の整数か null です。**0 は拒否されます**（アップロード直後に削除されてしまうため）。定義されていないフィールドも、黙って無視せず拒否します。データが削除されていると信じている一方で実際には何も起きていない状態が最悪の誤りだからです。チームは組織とインスタンスが許す範囲で短縮のみ可能です。 |
| GET | `/api/retention/plan` | bearer | `files:read` | role | — | 現在のポリシーが削除する「予定」のみを返し、実際には何も変更しません。対象のオブジェクトツリー、派生オブジェクト、ジョブのペイロード、そしてリーガルホールドによって保護されている件数を示します。保持ルールは無人で実行されるため、ドライランが最も必要な操作です。リーガルホールド中のオブジェクトは後から除外されるのではなく計画自体に現れないため、ルールが触れられないものを計画が約束することはありません。 |
| POST | `/api/repo-obj/:id/legal-hold` | bearer | `files:manage` | resource | — | オブジェクトにリーガルホールドを設定または解除します：`{"hold": true\|false}`。ホールド中は「ルールによる」削除が拒否され、保持スイープはそのオブジェクトを飛ばし、件数を報告します。これは r4 がプレフィックス単位の操作を構築する土台となるフラグであり、保持ルールと同時に提供されます。削除をともなうスケジュールは一方通行であり、それを止められるのはホールドだけだからです。 |
| GET | `/api/executor-policy` | bearer | `instance:manage` | role | — | インスタンスのエグゼキュータポリシー（#91 要件4）。機密ラベルごとに、そのラベルが付いた文書のテキストを送ってよいエグゼキュータを示します。`attribute` はラベルを読み取る LAY-4 オブジェクト属性の名前、`unknown_executors` はどのエグゼキュータも名乗らない名前の一覧です。ポリシー内の綴り間違いは安全側に倒れる（送信されない）ため、書き込み時に拒否せず読み取り時に報告します。 |
| PUT | `/api/executor-policy` | bearer | `instance:manage` | role | — | インスタンスのエグゼキュータポリシーを設定します：`{"labels": {"<label>": {"executors": [...], "default_model": false, "allow_redacted": true}}}`。この一覧が規制するのは**マスキングされていない**テキストです。マスキング済みのテキストは `allow_redacted` が false でない限り送信できます。未知のフィールドは無視せず拒否します。どちらの層にもポリシー文書がない場合、文書にどのラベルが付いていても規制は行われません。 |
| DELETE | `/api/executor-policy` | bearer | `instance:manage` | role | — | インスタンスのエグゼキュータポリシーを削除します。この機能を停止する方法はこれだけです：`{"labels": {}}` でもポリシーは設定済みとみなされ、設定済みのポリシーは記述のないラベルをすべて拒否します。組織（org）のポリシーがある場合は、それが単独で適用されます。 |
| GET | `/api/session-policy` | bearer | `instance:manage` | role | — | インスタンスのセッションタイムアウト（issue #38）：idle_seconds、absolute_seconds、warn_seconds と、出荷時の既定値および許容範囲。 |
| PUT | `/api/session-policy` | bearer | `instance:manage` | role | — | インスタンスのセッションタイムアウトを設定する。フィールドに null を指定するとその軸に上限を設けない。会社はこれを厳しくできるが、緩めることはできない。 |
| POST | `/api/branding/logo` | bearer | `instance:manage` | role | — | インスタンスロゴをアップロード（マークとワードマークを置き換えます） |
| GET | `/api/i18n/catalog` | public | — | — | — | ?locale= に対するコンソールの文字列。サーバー側でフォールバックチェーンを通して解決済み。公開：サインイン画面が必要とします。 |
| PUT | `/api/i18n` | bearer | `instance:manage` | role | — | インスタンスのデフォルト言語と、ユーザーが切り替える可否を設定します。 |
| GET | `/api/l10n/coverage` | bearer | `localization:read` | role | — | ローカライゼーションマネージャーのカタログのロケール別カバレッジ：総数、承認済み、機械翻訳、未翻訳、古いもの。 |
| GET | `/api/l10n/messages` | bearer | `localization:read` | role | — | 1つのロケールのメッセージ。?status=、?ns=、?q= で絞り込み、ページ送りできます。 |
| POST | `/api/l10n/import` | bearer | `localization:manage` | role | — | ディスク上のカタログをマネージャーのテーブルに取り込む。 |
| POST | `/api/l10n/export` | bearer | `localization:manage` | role | — | ロケールの承認済み文字列を locales/<locale>.json に書き戻す。承認済みが何もないロケールは拒否します。 |
| POST | `/api/l10n/draft` | bearer | `localization:manage` | role | — | ロケールの未翻訳文字列に対して AI の下書きを、20件ずつのスケジューラジョブでキューに入れる。クォータで計量されます。 |
| POST | `/api/l10n/discard` | bearer | `localization:manage` | role | — | ロケールの機械翻訳の下書きを削除する（人の作業には触れません）。 |
| PUT | `/api/l10n/messages/:id` | bearer | `localization:translate` | role | — | 1メッセージの翻訳を提出します。 |
| POST | `/api/l10n/review/:id` | bearer | `localization:review` | role | — | 翻訳を承認または差し戻す。翻訳者は自分の翻訳を承認できません。 |
| GET | `/api/beta/config` | public | — | — | — | 公開されたオンボーディング体験の公共セグメント（フィールド、コピー、テーマ）が1つの言語で表示されます。 |
| OPTIONS | `/api/beta/signup` | public | — | — | — | サンドボックス化された Tier-C テンプレートのための CORS プリフライト。 |
| OPTIONS | `/api/beta/config` | public | — | — | — | サンドボックス化された Tier-C テンプレートのための CORS プリフライト。 |
| OPTIONS | `/api/beta/challenge` | public | — | — | — | サンドボックス化された Tier-C テンプレートのための CORS プリフライト。 |
| GET | `/api/beta/experience` | bearer | — | — | — | チームの下書きのオンボーディング体験（判定プロンプトを含む）。 |
| PUT | `/api/beta/experience` | bearer | — | — | — | オンボーディング体験のドラフトを保存します。 |
| POST | `/api/beta/experience/publish` | bearer | — | — | — | 保存済みの下書きを公開する；以後は環境変数で投入された既定値より優先されます。 |
| POST | `/api/beta/assets` | bearer | — | — | — | オンボーディング資産（ロゴ、ヒーロー画像、フォント）をアップロード（base64でJSON形式）、2MiBまで |
| GET | `/api/beta/assets` | bearer | — | — | — | チームのオンボーディング資産をリストします。 |
| GET | `/api/beta/asset/:id` | public | — | — | — | オンボーディングアセットを1つ配信する。公開：申込フローとブランディングロゴはトークンなしで読み込みます。 |
| DELETE | `/api/beta/asset/:id` | bearer | — | — | — | オンボーディングアセットを削除します。 |
| GET | `/api/beta/challenge` | public | — | — | — | 申込前に申込フローが解く proof-of-work チャレンジ。 |
| POST | `/api/beta/signup` | public | — | — | — | オンボーディングフォームを送信する：公開された体験に対して検証され、不正利用対策で制限され、モデルが設定されていればモデルが判定します。 |
| GET | `/api/beta/prospects` | bearer | — | — | — | 申込フローが捕捉した見込み客を、シグナルと判定とともに一覧する。 |
| POST | `/api/beta/prospects/:id/decide` | bearer | — | — | — | 見込み客を受け入れる、または辞退する。 |
| POST | `/api/bootstrap` | public | — | — | — | 初回のみ：オペレーター、最初の組織とチームを作成する。オペレーターのトークンを返します。インスタンスにユーザーがいれば拒否します。 |
| POST | `/api/provision` | provision | — | — | — | ホストモード：このインスタンスに所有者1名とマジックアクティベーションリンクをプロビジョニングする。 |
| POST | `/api/activate` | public | — | — | — | ホストモード：アクティベーショントークンを交換し、所有者のパスワードを設定します |
| POST | `/api/instance/suspend` | provision | — | — | — | ホストモード：テナントを一時停止（書き込みは402で拒否されます） |
| POST | `/api/instance/resume` | provision | — | — | — | ホストモード：一時停止したテナントを再開 |
| POST | `/api/instance/quota` | provision | — | — | — | ホストモード：テナントチームのクォータ制限を設定します。 |
| POST | `/api/password-reset` | public | — | — | — | パスワードリセットのリンクを要求します：{address}。公開エンドポイントであり、そのアドレスにアカウントがあるかどうかに関わらず同じ応答を返します — 両者を区別するリセットエンドポイントは、入力できる者すべてにアカウントを列挙させることになり、これは #117 がサインイン画面でタイミングオラクルを解消したのと同じ問題です。リンクは確認済みのアドレスにのみ、かつ有効なアカウントに対してのみ送信されるため、一度も応答していないアドレスには何も送られません。見知らぬ相手が指定した宛先にインスタンスからメールを送らせるエンドポイントであるため、アドレスごとと送信元ごとの両方で制限し、429 を返します。送信手段が設定されていない場合は何もキューに入らず、応答は同じです。リセットはトランザクショナルであり通知カテゴリを無視します — そうでなければ最後のカテゴリをオフにすることが、恒久的に自分を締め出す手段になってしまいます。 |
| POST | `/api/password-reset/confirm` | public | — | — | — | リセットリンクから新しいパスワードを設定します：{token, password}。公開でベアラトークンを伴いません。要求している本人は定義上サインインできないため、これは避けられません。トークンは一度だけ有効で、1時間で失効し、他の目的で発行されたものは拒否されます。すべてのセッションは失効し、サインインのスロットルは解除されます。`users.status` は意図的に変更しないため、停止されたアカウントは停止されたままです。セッションが返されるのはアカウントに第二要素がない場合のみです — TOTP が登録されている場合は `signed_in` が false となり、本人は認証コードでサインインします。この経路はそれを強制するチェックを通らないためです。どのような理由で失敗しても、返される拒否は一つです。 |
| POST | `/api/login` | public | — | — | — | ユーザー名とパスワード（2FA 有効時は TOTP コードも）でサインインする。ベアラートークンを返す。試行はアドレス単位とアカウント単位で制限され、遅延は段階的に伸びる（429 と `Retry-After`）。すべての試行は `user.login` として監査に記録される。運用者が TMACH_LOGIN_LOCK_FAILURES を設定した場合はアカウントがロックされる（423、解除は運用者によるパスワードリセット）。 |
| GET | `/api/sessions` | bearer | — | — | — | 呼び出し元自身のブラウザセッション一覧 — プレフィックス、作成時刻と最終使用時刻、有効期限、そしてこのリクエストが使っているセッションの印。トークンそのものは返さない。 |
| POST | `/api/logout` | bearer | — | — | — | このリクエストが使っているセッションを終了する。これ以前はコンソールのサインアウトが何も呼んでいなかったため、ベアラーは期限まで有効なままだった。 |
| DELETE | `/api/sessions` | bearer | — | — | — | 呼び出し元の「他のすべて」のセッションを終了する（他の場所からサインアウト）。すべてではない — パスワード変更はすべてを終了するが、こちらは今使っているセッションを残す。 |
| DELETE | `/api/sessions/:id` | bearer | — | — | — | 呼び出し元自身のセッションを 1 つ終了する。自分のものでないセッションと存在しないセッションは同じ 404 を返す。 |
| POST | `/api/2fa/enable` | bearer | — | — | — | 呼び出し元の TOTP 二要素認証を有効にします。シークレットと単回使用のリカバリコード一組を、一度だけ返します。 |
| POST | `/api/2fa/recovery-codes` | bearer | — | — | — | 単回使用のリカバリコードを新しく一組発行し、未使用のものはすべて無効化します。一度だけ返されます（issue #26）。 |
| GET | `/api/2fa/recovery-codes` | bearer | — | — | — | 呼び出し元のリカバリコードのうち、未使用のものが何件残っているか。コード自体は返しません。 |
| DELETE | `/api/2fa` | bearer | — | — | — | 呼び出し元自身の TOTP を無効化します。古いシードとそのリカバリコードは使えなくなり、再登録が必要です。 |
| DELETE | `/api/admin/users/:id/2fa` | bearer | `instance:manage` | role | — | ユーザーの TOTP シードを失効させます（issue #19）。データベースダンプに残っている可能性のあるシードは、本人が使うことでは交換できないため、オペレーターが再登録を強制できます。 |
| POST | `/api/password` | bearer | — | — | — | 呼び出し元のパスワードを変更する。古いパスワードで発行され得たセッションは、この呼び出し自身のものも含めてすべて失効するため、再度サインインが必要です。マシン用トークン（api、worker）はそのまま残ります。 |
| GET | `/api/whoami` | bearer | — | — | — | 呼び出し元：ユーザー、チーム、オペレーターフラグ、組織、組織ロール、ロケール、権限。 |
| POST | `/api/profile` | bearer | — | — | — | 呼び出し元自身の永続的な設定を更新する: `locale` と `timezone`（IANA ゾーン名、例: "Europe/London"）。どちらか一方だけでも送信できます。未知のタイムゾーンは暗黙に置き換えられず拒否されます — 入力ミスで黙って UTC を割り当てられた人は、間違った時刻に届いたレポートで初めて気づくことになります。応答には有効なタイムゾーンと、どの層がそれを決めたかが含まれます。 |
| POST | `/api/members` | bearer | `members:manage` | role | — | 呼び出し元のチームに役割付きで人を追加します。二つの形式があります。`username` を指定した場合は従来どおりで、アカウントは active として作成され、応答にはそのアカウントの `*:*` セッショントークンが含まれます — スクリプトには適切ですが、呼び出し元が他人のアカウントの資格情報を持つことになります。`email` を指定した場合は招待になります：アカウントは `invited` として作成されるためサインインできず、アドレスは `users.email` に書き込まれず保留として保持され（応答するまで何も検証されません）、リンクがメールで送られ、応答にトークンは含まれません — 招待された本人が自分でパスワードを選び、リンクの引き換えがアカウントの有効化とアドレスの証明の両方を行うため、二通目の確認メッセージは送られません。ユーザー名をアドレスと別にしたい場合は `email` と併せて `username` を指定できます。既定ではアドレスがユーザー名になります。送信手段のないインスタンスでは何も送られず、手渡しできるようにリンクが一度だけ返されます — 行動できない招待は手渡しの招待より悪いので、これが唯一の誠実な答えです。 |
| POST | `/api/members/:id/invite` | bearer | `members:manage` | role | — | 招待を再送します。まだ承諾していないメンバーに対してのみ可能です。有効なアカウントに対して行えば、パスワードを設定するリンクを発行することになり、それはパスワードのリセットです — リセットには専用のルート、専用のスロットル、より短い有効期限、そしてアドレスにアカウントがあるかどうかを明かさない応答があります。招待そのものを再投稿するとその時点でユーザー名が存在するため 409 になるので、これがなければ期限切れの招待は運用者を介さない限り相手に届かなくなります。アドレスを再請求すると有効期限が更新され、古いリンクは無効になります。 |
| GET | `/api/members` | bearer | — | — | — | チームのメンバーと役割 |
| GET | `/api/timezones` | bearer | — | — | — | このインスタンスがデータを持つすべての IANA タイムゾーン。ソース中のリストではなく、ディスク上の tz データベースから導出されるため、tzdata の更新にリリースは不要です。 |
| PATCH | `/api/members/:id` | bearer | `members:manage` | role | — | メンバーのチームロールを変更する：{role}。最後のオーナーは降格できません — オーナーのいないチームは、それを修正する権限を誰にも付与できないためです。 |
| DELETE | `/api/members/:id` | bearer | `members:manage` | role | — | メンバーをチームから外す：メンバーシップを無効化し、そのメンバーがこのチームに対して保持しているトークンをすべて失効させます。最後のオーナーは削除できません。 |
| GET | `/api/admin/status` | bearer | `instance:read` | role | — | インスタンスの状態：バージョンとビルド、KDF、TLS、マルチテナント、保存時暗号化の状態、データベースの方言、スキーマの適用済み／保留中のマイグレーション、有効なブロブストア、ドレインの待機時間、そしてユーザー・チーム・組織の件数。 |
| POST | `/api/orgs` | superadmin | `instance:manage` | role | — | 会社を作成：org、最初のチーム、所有者。明示的なスラッグは自然キーです（再実行で409エラー） |
| GET | `/api/orgs` | superadmin | `instance:manage` | role | — | インスタンス上のすべての組織をリスト表示します。 |
| POST | `/api/orgs/:ref/suspend` | superadmin | `instance:manage` | role | — | 会社（id またはスラッグ）を停止する；その中のすべてのチームが読み取り専用になります。 |
| POST | `/api/orgs/:ref/resume` | superadmin | `instance:manage` | role | — | 一時停止中の企業を再開します。 |
| POST | `/api/orgs/:ref/quota` | superadmin | `instance:manage` | role | — | 組織レベルのクォータを設定；チームはその下に配置されます |
| GET | `/api/orgs/:ref` | superadmin | `instance:manage` | role | — | 1つの会社、そのチームとクォータ。 |
| PATCH | `/api/orgs/:ref` | superadmin | `instance:manage` | role | — | 会社の名前を変更する、プランを変更する（そのプランの上限を再適用します）、および／またはホスト名を設定する（{domain}、null でクリア）：そのホストで配信されるコンソールは、サインイン前から会社のブランディングをまといます（TEN-2d）。 |
| POST | `/api/admin/users/:id/tokens` | bearer | `instance:manage` | role | — | サービスアカウント用のマシントークンを発行します：{name?, scopes?, ttl?}。ttl は秒数か "never" です。監視プローブ、ハーベスト、バックアップはサインインしないうえ、`POST /api/tokens` は呼び出した本人のために発行するので、これがなければ、そのようなアカウントが長寿命のトークンを持つ唯一の方法は、自分自身が `settings:manage` を持つことでした。監査には、発行した運用者と、そのトークンが代弁するアカウントの両方が記録されます。運用者アカウントは拒否されます。運用者はサインインして `POST /api/tokens` を使います。 |
| POST | `/api/admin/users/:id/password` | bearer | `instance:manage` | role | — | サインインできず、メールも受け取れないユーザーのパスワードを設定します：{new_password} — 確認済みのアドレスがない場合や、送信手段が設定されていないインスタンスの場合です。そのユーザーのセッションは失効します。メールが使える環境では POST /api/password-reset がセルフサービスの経路であり、運用者を必要としません。 |
| POST | `/api/admin/seed-tenants` | superadmin | `instance:manage` | role | — | 既知の開発用パスワードで Acme と Globex を投入する — デモ用の固定データのみ。 |
| GET | `/api/org` | org-admin | `org:read` | role | — | 呼び出し元の会社 |
| GET | `/api/org/teams` | org-admin | `org:read` | role | — | 呼び出し元の会社のチーム。 |
| POST | `/api/org/teams` | org-admin | `org:manage` | role | — | 呼び元の会社でチームを作成します。 |
| POST | `/api/org/teams/:ref/quota` | org-admin | `org:manage` | role | — | 組織管理プレーンから単一チームのクォータ上限を設定する（issue #113）: 呼び出し元自身の会社に属するチームを id または slug で指定し、{dimension, limit, window?} を渡します。チーム層の POST /api/quota は常に呼び出し元自身のチームにしか設定しないため、これがないと複数チームを管理する組織管理者はチームごとにトークンを持つ必要がありました。会社外のチームは 404 を返します — この呼び出し元にとっては存在しません。 |
| GET | `/api/org/members` | org-admin | `org:manage` | role | — | 呼び出し元の会社の人物一覧です（org 管理者向け）。各行に組織ロール、チームロール、メールアドレスが確認済みか保留中かが入ります。アドレス自体はこの応答に含まれず、どちらのフラグも復旧手段ではありません。確認済みのアドレスがない人はパスワード再設定のリンクを受け取れず、管理者はこの一覧でそれを見つけられます。 |
| POST | `/api/org/members` | org-admin | `org:manage` | role | — | 呼び出し元の会社のチームに人物を追加します。オプションで組織ロール（org_admin、org_owner、org_reader）も指定できます。チーム側と同じ二つの形式があります。username ではアカウントが作成され、応答はこれまでどおりそのアカウントの *:* セッションを返します。email では招待になり、応答にセッションは含まれません。アカウントは invited で作成され、アドレスは承諾まで保留となり、リンクがメールで送られます。承諾するとアカウントが有効になり、アドレスも確認済みになります。招待された org_admin は承諾時に org_admin になります。メール送信の設定がないインスタンスでは、リンクが一度だけ返るので手渡しできます。 |
| POST | `/api/org/members/:id/invite` | org-admin | `org:manage` | role | — | まだ承諾していないメンバーに会社の招待を再送します。チーム側ルートの会社版です。組織管理者は通常、その人物が加わるチームのメンバーではないため、このルートが必要になります。別の会社のメンバーには 404 を返します。 |
| PATCH | `/api/org/members/:id` | org-admin | `org:manage` | role | — | 人の組織ロールを設定またはクリアする — 既存ユーザーを org_reader にする方法（TEN-2h）。自分自身には不可。 |
| GET | `/api/org/contacts` | org-admin | `org:read` | role | — | 会社外の相手を新しい順に、抑止状態とともに返します。`?status=active` または `?status=suppressed` で絞り込めます。アドレスがこの応答に含まれるのは、これが会社自身の取引先の記録であり、このルートが会社の管理面だからです。 |
| POST | `/api/org/contacts` | org-admin | `org:manage` | role | — | 会社外の相手を追加します: {address, name?, org_name?, locale?}。アドレスは会社内で一意で、大文字小文字を区別せずに比較します。重複は統合せず拒否します。同じサプライヤーを二度追加するのは誤りであり、黙って統合すると同じアドレスに別の名前を入力した事実が隠れるためです。 |
| GET | `/api/org/contacts/:id` | org-admin | `org:read` | role | — | 会社外の相手を 1 件返します。他社の ID は 404 になります。スコープは SQL 文の中にあるためです。 |
| PATCH | `/api/org/contacts/:id` | org-admin | `org:manage` | role | — | 抑止または抑止の解除: {status, reason?}。抑止は、クォータを消費する前にそのアドレスへの送信をすべて拒否します。また、1 回の失敗報告は配信されなかった証明ではなく試行の証拠にすぎないため（RFC 3464）、抑止は解除できます。 |
| DELETE | `/api/org/contacts/:id` | org-admin | `org:manage` | role | — | 会社外の相手を消去します: 連絡先、そのアクショントークン、その配信行、およびその相手が送った返信を 1 つのトランザクションで削除します。監査ログは送信が行われた事実だけを保持し、アドレスは保持しません。監査ログは連鎖・エクスポートされ、消去後も保存されるためです。 |
| GET | `/api/org/inbound` | org-admin | `org:read` | role | — | 会社の受信メールボックスに届いた返信を新しい順に返します: 差出人、件名、本文、受信時刻、およびそのメッセージが `stored` か `quarantined` か。`quarantined` はトークンの有効期限が切れた後に届いた返信で、表示はできますが操作はできません。プラットフォームは保存するだけで、文面を理解しようとはしません。表示するのはプロダクトの仕事です。受信箱はプラグインであり、コアがプラグインを要求してはならないためです。 |
| POST | `/api/org/mail` | org-admin | `org:mail` | role | — | 会社外の相手にメッセージを送信します: {contact, template, data, link}。文言は固定のテンプレート登録から取得し、`data` は ID のみを運び、文章は運びません。呼び出し側が任意の本文と任意の宛先を渡せるメール API は、インスタンス自身の From 識別情報を背負ったスパム送信装置になるためです。抑止された連絡先、送信経路の未設定、重複は、いずれも通常の状態なのでエラーではなく `{queued: 0, reason}` を返します。 |
| GET | `/api/org/audit` | org-admin | `org:read` | role | — | 会社の監査ログ。 |
| GET | `/api/org/retention` | org-admin | `org:read` | role | — | 会社自身の保持ルール（#86 r3）。組織は自社のデータについてインスタンスが許す期間を短縮できますが、延長はできません。 |
| PUT | `/api/org/retention` | org-admin | `org:manage` | role | — | 会社の保持ルールを設定します。語彙と拒否条件はチーム向けの経路と同一で、チームに適用される実効値はインスタンス・組織・チームのうち最短のものになります。 |
| GET | `/api/timezone` | bearer | `instance:read` | role | — | インスタンス既定のタイムゾーン、何も設定されていないときに使われるフォールバック（UTC）、およびこのインスタンスがデータを持つゾーン数。 |
| PUT | `/api/timezone` | bearer | `instance:manage` | role | — | インスタンス既定のタイムゾーンを設定する: {timezone}。これは下限ではなくフォールバックです — タイムゾーンは制御ではなく、間違った時計を強制して守られる人はいないため、会社も個人もそれぞれ自分のものを選べます。 |
| GET | `/api/org/timezone` | org-admin | `org:read` | role | — | 会社自身の既定タイムゾーン、インスタンスの既定、および自分で設定していないこの会社のメンバーに適用される値。 |
| PUT | `/api/org/timezone` | org-admin | `org:manage` | role | — | 会社の既定タイムゾーンを設定する: {timezone}。ユーザー自身の選択は引き続きこれより優先されます。 |
| DELETE | `/api/org/timezone` | org-admin | `org:manage` | role | — | 会社の既定タイムゾーンを削除する。所属ユーザーはインスタンス既定にフォールバックします。 |
| GET | `/api/org/executor-policy` | org-admin | `org:read` | role | — | 会社自身のエグゼキュータポリシー、インスタンスのポリシー、実効ポリシー、および各ラベルをどの層が指定したかを示す `sources`。両方の層が同じラベルを指定している場合、許可されるエグゼキュータはその**積集合**となり、両方のフラグは AND されます。つまり会社はインスタンスが許可する範囲を狭めることだけができ、広げることはできません。片方の層だけが指定したラベルは、その層の判断に従います。 |
| PUT | `/api/org/executor-policy` | org-admin | `org:manage` | role | — | 会社のエグゼキュータポリシーを設定します。語彙と拒否の条件はインスタンス側のルートと同じです。応答には保存した内容だけでなく実効ポリシーも含まれます。インスタンスがそのラベルに対して許可していないエグゼキュータを会社が指定した場合、結果は積集合になるためです。 |
| DELETE | `/api/org/executor-policy` | org-admin | `org:manage` | role | — | 会社のエグゼキュータポリシーを削除します。その会社の文書はインスタンスのポリシーに従うようになります。どちらの層も指定していないラベルは拒否されるため、あるラベルを指定していた唯一のポリシーを削除すると、そのラベルのテキストはどこへも送られなくなります。 |
| GET | `/api/org/session-policy` | org-admin | `org:read` | role | — | 会社自身のセッションタイムアウト、インスタンスのもの、そしてインスタンスの下限を適用した実効ポリシー。 |
| PUT | `/api/org/session-policy` | org-admin | `org:manage` | role | — | 会社のセッションタイムアウトを設定する。厳しくする変更だけが有効になる：インスタンスより緩い値を指定すると、インスタンスの値が返されます。 |
| DELETE | `/api/org/session-policy` | org-admin | `org:manage` | role | — | 会社のセッションタイムアウトを取り下げる；そのユーザーはインスタンスのポリシーに戻ります。 |
| GET | `/api/org/branding` | org-admin | `org:read` | role | — | 会社自身のブランディング（TEN-2d）— 何も設定していなければ、own:false を添えてインスタンスのもの。 |
| PUT | `/api/org/branding` | org-admin | `org:manage` | role | — | 会社のタイトル・タグライン・ロゴ・テーマを設定する：会社のホスト名で、またその会社のサインイン済みユーザーに対して、コンソールがまとうもの。テーマトークンはインスタンスの場合とまったく同じように検証され、コントラストの下限で制限されます。 |
| DELETE | `/api/org/branding` | org-admin | `org:manage` | role | — | 会社のブランディングを取り下げる；そのユーザーには再びインスタンスのものが表示されます。 |
| POST | `/api/org/branding/logo` | org-admin | `org:manage` | role | — | 会社のロゴをアップロードし（base64）、会社のマークにする。 |
| POST | `/api/notes` | bearer | `notes:write` | role | — | 公開範囲を指定してノートを作成する。 `template: true` を指定すると、そのノートはテンプレートになります。コンソールは新しいノートの出発点としてテンプレートを提示します。それ以外は通常のノートと同じです。 |
| GET | `/api/notes` | bearer | `notes:read` | role | — | 呼び出し元が読めるノートを新しい順に 1 ページ分一覧し、`total`、`limit`、`offset` を併せて返します。`?limit=` の既定値は 50 で、上限は 200、`?offset=` で先へ進みます。`?tag=` は繰り返し指定でき、複数指定した場合は AND になります。`?scope=org` は会社内のすべてのチームにわたります（org_reader にはチーム公開のノートだけが見え、非公開のものは見えません）。`total` はウィンドウの件数で、呼び出し元が読める件数ではないため、ページが短く返ることがあります。 `?template=1` はテンプレートだけを、`?template=0` はテンプレート以外を一覧します。どのノートにも `template` が付きます。 |
| POST | `/api/documents` | bearer | `files:write` | role | — | テキストドキュメントを作成する（content_type が text/markdown のrepositoryオブジェクト）。`key` はプロジェクトへの振り分けに使います（#239）。末尾が `/` のキーはフォルダとして扱われ、ファイル名はタイトルから作られます。完全なキーはそのまま使われ、未指定または空欄の場合は従来どおり `documents/<slug>-<id8>.md` を組み立てます。 |
| GET | `/api/documents` | bearer | `files:read` | role | — | 文書をリスト表示します。対象はチーム内の派生でない `text/markdown` オブジェクトすべてで、`?prefix=` で 1 つのプロジェクトに絞り込めます。`folders` はそのプレフィックスの直下にあるパスを返します。実在するキーから導出され、呼び出し元が読めるものだけに絞られます。 |
| GET | `/api/documents/:id` | bearer | `files:read` | resource | — | 一つのテキストドキュメントとその本文。 |
| PUT | `/api/documents/:id` | bearer | `files:write` | resource | — | テキスト文書のタイトル・本文・公開範囲を更新する（新しいバージョン）。 |
| DELETE | `/api/documents/:id` | bearer | `files:delete` | resource | — | テキストドキュメントを削除します。 |
| GET | `/api/note-tags` | bearer | `notes:read` | role | — | チームで使用されているすべてのタグと、呼び出し元が読めるノートのうちそのタグを持つ件数。この一覧はそれらのノートのタグから導出されます (#245) — どのタグが存在するかは保存しないため、タグが空になることはなく、最後のノートから外れた時点で存在しなくなります。?scope=org は会社全体を対象にします。 |
| POST | `/api/notes/import` | bearer | `notes:write` | role | — | org ファイルをノートとしてインポートします（#246）。リクエストの BODY が org のテキスト自身で JSON ではないため、`curl --data-binary @note.org` がそのすべてです。`?visibility=` でノートの 可視性を指定します。`#+TITLE:` が見出し、`#+FILETAGS:` がタグになり、入力されたタグと同じ 正規化を通ります。それ以外はそのまま本文になります。`#+TITLE:` のないファイルは見出しなしで インポートされ、リンクは見出しで解決するため、その場合は ID でのみ到達できます。コントロール プレーン自身のボディ上限より十分小さい上限が設けられています。より大きな文書はリポジトリに 置いてください。 |
| GET | `/api/notes/graph` | bearer | `notes:read` | role | — | チームのノートグラフをノードとエッジとして返します (#247)。`?note=<id>` が既定のビューで、コンソールが要求するのもこれです。指定したノートの近傍を返し、`?depth=` でホップ数 (1〜3、範囲外は丸め) を指定します。無向グラフなのは、どこからリンクされているかが読む人の関心の半分だからです。`?note=` が無い場合はチーム全体を返し、孤立したノートも含みます。ノード数には上限があります。`truncated` は一部が省かれたことを示し、`reason` はどの上限に達したかを示します (`cap` は図に収まらない大きさのチーム、`neighbourhood` は図が埋まった探索、`scan` はリンクの読み取り範囲)。どのノートにも解決しないターゲットは、著者が書いた文字列を持つ独立したノードになります。そのため、まだ誰も書いていないノートが、複数のノートが指している対象として見えます。2 つのノートが共有するタイトルを指すターゲットはどちらにも解決しないため、`ambiguous` として数えるだけです。相手側を呼び出し元が読めないエッジは、リンクの読み取りと同じく単に存在しません。ノートグラフはチーム自身が書いたリンクであり、ナレッジグラフとは結合されません。 |
| GET | `/api/notes/tidy` | bearer | `notes:read` | role | — | チームのノートをつなげておくための 2 つの一覧です。`unlinked` は、どのノートにもリンクせず、どのノートからもリンクされていないノートです。`broken` は行き先が解決できないリンクで、それぞれリンクを持つノートと `reason` (`missing` または `ambiguous`) が付きます。どちらもリンクパネルと同じく呼び出し元の権限で解決されるため、呼び出し元が読めないノートへのリンクは `missing` と報告され、そのようなノートからのリンクは数えられません。ドキュメントやブックマークへのリンクがあっても、ノートは unlinked の一覧から外れません。各一覧は最大 100 件で、隣の `_total` が総数を示します。チームのリンクが 1 回の読み取りで走査できる数を超える場合、`truncated` は true、`unlinked` は null になり、`broken` は一部だけの可能性があります。 |
| POST | `/api/notes/:id/share` | bearer | `notes:manage` | resource | — | ユーザー（所有者、またはnotes:manage）とメモを共有します。与えられた権限はnotes:*のものでなければなりません。 |
| POST | `/api/notes/:id/autotag` | bearer | `notes:write` | resource | — | 1 つのノートについてモデルにトピックタグを求め、ノート自身の言語でそれを追加します (#245)。既存のタグが削除されることはありません。`added` と、それとは別に `dropped` — モデルが提案したが使用できないタグ — を返します。モデル呼び出しは 1 回で、チームに対して計測されます。 |
| GET | `/api/notes/:id/links` | bearer | `notes:read` | resource | — | このノートがリンクしている先と、このノートにリンクしている元（#246）。`links` は本文に現れる順の発リンク、`backlinks` は同じテーブルを逆向きに読んだものです。存在しないノートへのリンクはリンク切れとして報告され、記述されたままのターゲットと理由（`missing`、または同じ見出しのノートが 2 件ある場合は `ambiguous`）が付きます。呼び出し元が読めないノートが相手側にあるリンクは、単に存在しません — 伏せたことを伝えると、他人のプライベートなノートの存在を示すことになるため、報告されません。 |
| GET | `/api/notes/:id` | bearer | `notes:read` | resource | — | 1件のノート。`?as=org` を付けると org ファイルとして返します — 本文の前に `#+TITLE:` と `#+FILETAGS:` を組み立て、添付として送ります。本文は `POST /api/notes/import` を通して バイト単位で往復します。形式を問わずエクスポートできます: Markdown のノートを org の封筒に 入れたものも読めるファイルであり、拒否すると「このノートをファイルとして渡してほしい」が、ファイルが欲しいかどうかとは無関係な宣言に左右されることになります。 |
| PUT | `/api/notes/:id` | bearer | `notes:write` | resource | — | ノートを更新します。 `template` (true または false) で、ノートをテンプレートにする、またはテンプレートから外すことができます。省略した場合は何も変わりません。 |
| DELETE | `/api/notes/:id` | bearer | `notes:delete` | resource | — | ノートを削除します。 |
| POST | `/api/ai/echo` | bearer | `chat:use` | role | — | クォータの動作確認用の、モデルを使わない計量付きエコー。 |
| POST | `/api/ai/chat` | bearer | `chat:use` | role | `chat` | モデルとの1ターン。`prompt` は文字列またはコンテンツパートのリスト。`response_format`（{type: text\|json_object\|json_schema}）はモデルまで引き渡され、応答がそれに従わない場合は拒否される。クォータ（ai.requests、ai.tokens.total）で受け入れ判定され、チームの ai.concurrency に従う。名前付きエグゼキュータへのルーティングには instance:manage が必要。`executor: @fleet`（#173）は「実行できる稼働中のプルワーカーならどれでもよい」という意味で、1台に固定せず、空いているホストをキューが選ぶ。併せてモデルを指定する場合は、ワーカーが宣言済みのモデルでなければならない。稼働中のどれも実行できないフリート要求は、ディスパッチの待ち時間を使い切る前に即座に拒否される。応答の `simulated: true` は、どのモデルも応答しなかったことを意味する。TMACH_MODEL_URL が未設定で、応答はプロンプトを決定的にエコーしたものである。実際にモデルを呼んだ場合、このキーは存在しない。`redact: true`（`redact_detectors` / `redact_terms` と併用、#91 要件2）は、識別子を安定したトークンに置き換えた「秘匿済み」テキストからリクエストを組み立て、応答を返す前に値を戻す。応答の `redaction` はどの検出器が動いたかを示す。これは文字列プロンプトを取る。コンテンツパートのプロンプトはどの検出器も読めない画像を含みうるため、その組み合わせは 400 となる。 |
| POST | `/api/ai/chat/stream` | bearer | `chat:use` | role | `chat` | 同じ1ターンを server-sent events で返し、終了時に計測する。response_format はストリーム終了後に判定され、最終イベントが `parsed` を、モデルが従わなかった場合は `schema_error` を、どのモデルも応答しなかった場合は`simulated: true` を伴う。`redact` はここでは無視されず拒否される（#91、RED-14）。トークンが2つのイベントに分割されうるため、値を戻すには応答全体をバッファする必要があるからである。POST /api/ai/chat を使うこと。`executor: @fleet` もここでは拒否される（#173）。ワーカーはジョブ行で応答全体を返すため転送すべきトークンストリームが存在せず、フリートを名乗りながらこのホストで処理すれば、どこで実行されたかを偽る誤ルーティングになるからである。 |
| POST | `/api/help` | bearer | `chat:use` | role | — | インスタンス自身のドキュメントに質問します (#183)。ヘルプコーパスからファイルパスによる引用付きで回答するか、回答できない理由を閉じた語彙の `reason` で返します: `unconfigured` (TMACH_EMBED_URL が未設定)、`empty` (何も取り込まれていない — `telemachus-help ingest` を実行)、`locale-empty`、`no-model`、`nothing-relevant` (ドキュメントに質問に近いものがない)、`uncited` (モデルが回答したがパッセージを一つも挙げなかった。通常はモデルが回答を辞退した場合)、`unfocused` (示されたパッセージをすべて挙げた。それでは何も区別できない — 実際のモデルで測定され、回答を辞退しながらまさにそうした)。すべての引用は実際に取得されたパッセージに対して照合されるため、モデルが捏造したパスは削除され報告されます。コーパスはチームのものではなくインスタンスのものなので、ドキュメントごとの権限はありません。質問には埋め込み一回と補完一回のコストがかかるため `chat:use` が必要で、`ai.help.total` と `ai.requests` に課金され、`ai.tokens.total` には意図的に課金されません。本文の `locale` はリクエストでネゴシエートされたロケールより優先されます。応答にはどのロケールが回答したかが含まれます。 |
| POST | `/api/agent` | bearer | `chat:use` | role | `agent` | チームの有効なツールに対してツールを使用するエージェントループを実行；すべてのツール呼び出しはRBACチェックとメーター処理が行われます。 |
| POST | `/api/translate/catalog` | bearer | `chat:use` | role | `translate` | ロケールカタログ全体を、プレースホルダーを保ったまま翻訳する。 |
| POST | `/api/translate` | bearer | `chat:use` | role | `translate` | 目標言語にテキストを翻訳し、チーム用語集を使用します。 |
| POST | `/api/translate/job` | bearer | `chat:use` | role | `translate` | リクエストの中で翻訳する代わりに、スケジューラのジョブとして翻訳します（#233）。202 を返し、ジョブ ID と `sections`（そのテキストが何回のモデル呼び出しに分割されたか）を伝えます。進捗は GET /api/jobs/:id で追えます — 開始後は `progress` を、完了後は結果に翻訳文を含みます。中止は POST /api/jobs/:id/cancel です。事前確認は同期ルートと同じで、上限を超えるテキストと予算の尽きたチームはどちらも行が作られる前に拒否されます。計測も同期ルートと同じくセクション単位なので、途中で中止されたジョブもすでに使った分はきちんと課金されます。 |
| GET | `/api/translate` | bearer | `chat:use` | role | — | チームの翻訳履歴 |
| POST | `/api/glossary` | bearer | `settings:manage` | role | — | 対象言語の用語集に用語を追加または更新する。 |
| GET | `/api/glossary` | bearer | `chat:use` | role | — | チーム用語集. |
| GET | `/api/ai/model` | bearer | — | — | — | 設定されているモデル（またはシミュレーションの代替が使われていること）。 |
| GET | `/api/model-roles` | bearer | — | — | — | チームの一括処理をロールごとにどのエグゼキュータへ送るか（utility：知識グラフとフィールド抽出、翻訳の下書き）、およびインスタンスの既定値。 |
| PUT | `/api/model-roles` | bearer | `settings:manage` | role | — | チームのモデルロールを設定する: {roles: {utility: <エグゼキュータ名> \| @fleet \| null}}。エグゼキュータは存在していなければならない。`@fleet`（#173）は、そのロールの処理を1台に固定せず、空いているプルワーカーに送る。null はインスタンス既定に戻し、次いでローカルモデルとなる。 |
| GET | `/api/executors` | bearer | — | — | — | ローカルエグゼキュータ、環境変数で設定されたプッシュ型、API で作成されたもの（プッシュ型、またはワーカー付きのプル型）を、状態とともに。 |
| POST | `/api/executors` | bearer | `instance:manage` | role | — | エグゼキュータを作成する：{name, mode: pull\|push, model?, url?, key?, capabilities?, org_id?}。プル型エグゼキュータのワーカートークンはこのレスポンスに含まれ、二度と表示されません。 |
| DELETE | `/api/executors/:id` | bearer | `instance:manage` | role | — | エグゼキュータを退役させる：ワーカートークンは失効し、保持していたジョブはキューに戻ります。 |
| GET | `/api/admin/workers` | bearer | `instance:read` | role | — | ワーカー群（FLEET-2）：各エグゼキュータの稼動状態、ワーカー自身の申告、保持中のジョブ、一定期間（?hours=、既定 24）の処理結果とリース失効の回数、直近の失敗 — さらにキュー：種別ごとの件数、最も古い待機ジョブの経過時間、そして稼動中のどのエグゼキュータでも実行できないリモートジョブの件数。この最後の数値は、深いキューを他の方法では説明できないものである：停止したワーカー群と稼動中のワーカー群は、件数だけでは同じように見える。すべての数値は導出され、クォータで保留されているジョブは実行不能には数えない — それは GET /api/jobs が `waiting` としてすでに示している。 その隣に `held_by_paused` がある：対応するホストが実行できるのに、作業を受け取らないと申告している待機中のリモート作業である。実行不能とは別に数えるのは、購入も解除も必要がなく、ホストが自力で再開しうるためである。両者は排他ではなく順序づけられており、どのホストも実行できない作業は、休止中のホストが何台あっても実行不能として数える。どちらの報告も最大二十件のジョブを挙げる。 |
| GET | `/api/admin/queue/flow` | bearer | `instance:read` | role | — | AIキューを流れる処理を、図として描くための数値（QVIZ, #184）: `?hours=`（既定24、最大720）の期間を固定した分刻みのグリッドで区切った投入・取得・完了の件数と、`breakdown`（待機中ジョブを分割する4つの状態を1回の走査で数えたもの。バーの合計が一致します）。すべての数値はジョブ行そのものから導出されるため、カウンタ用テーブルも保持期間の設定も不要で、遡れる範囲は既存の保持ルールが残している分です。空の分も0として返します。停止したキューが繁忙なキューと同じ形に描かれてはならないためです。1,440区間を超える場合は期間を縮めるのではなく区間幅を広げます。どちらかは `bucket_seconds` が示します。 |
| GET | `/api/admin/jobs/:id/trail` | bearer | `instance:read` | role | — | 1件のジョブがフリートを渡り歩いた経路を古い順に返します: 各試行をどの機器が保持し、どれがいつ、なぜ手放したか。リーパーと返却がすでに書いている監査エントリから読み戻します。いずれも行が再キューされる前に書かれます。再キューは `executor_id` を消すため、その後はどのホストが処理を落としたかを示すものが残らないからです。3台が1回ずつと1台が3回は別の話であり、試行カウンタでは区別できません。ペイロード・結果・エラーメッセージは含みません。 |
| GET | `/api/admin/queue` | bearer | `instance:read` | role | — | キューを全チーム横断でジョブ単位に表示する（FLEET-4）：各行の待機時間、試行回数、保持しているホスト、リースの残り時間、そして待機中のジョブについては、プラットフォームがなぜ保留しているか（`waiting`、GET /api/jobs が返すものと同じ理由）と、そもそも稼働中のワーカーで実行できるのか（`runnable`）。絞り込みは `kind`、`status`、`executor`、`team`。`limit`（最大200）と `offset` でページングし、`total` は絞り込み後の総件数である。`status=queued` を指定した場合、並び順は要求処理そのものの順序になるため、先頭が本当に次のジョブである — どの並び順になったかは `order` が示す。ペイロードと結果は含まない：キューは種別、待機時間、チーム、保持しているホストで管理するものであり、この読み取りはインスタンス上のすべてのチームにまたがる。 |
| POST | `/api/executors/:id/rotate-token` | bearer | `instance:manage` | role | — | プルエグゼキュータに新しいワーカートークンを発行する（issue #60）。新しいトークンはこのレスポンスにのみ含まれ、二度と表示されません。置き換えられたトークンは `overlap_seconds` のあいだ有効なままなので、ホストが停止する時間帯を作らずに再デプロイできます。自分でローテーションできないワーカー向け、そして漏洩が疑われるトークン向けの経路です — ワーカー自身の呼び出しとは異なり、ローテーションの頻度を理由に拒否されることはありません。 |
| POST | `/api/executors/:id/drain` | bearer | `instance:manage` | role | — | プルエグゼキュータをローテーションから外す（FLEET-3）：新しい仕事は渡されず、トークンは保持されるため、要求とハートビートを続け、稼働していることが見える状態を保つ。トークンを失効させる廃止とは異なり、元に戻せる。すでに保持しているジョブはそのまま実行される — 実行中の作業を止めるのはキャンセルの役目である。 |
| POST | `/api/executors/:id/resume` | bearer | `instance:manage` | role | — | 停止したエグゼキュータをローテーションに戻す（FLEET-3）。次回の要求から再び仕事を受け取る。 |
| POST | `/api/org/executors` | org-admin | `org:manage` | role | — | 呼び出し元の会社に紐づくエグゼキュータを作成する（TEN-2e）：その会社のチームにだけ提供されます。 |
| POST | `/api/workers/claim` | bearer | `jobs:execute` | role | — | プル型ワーカーが実行可能な次のリモートジョブを取得する：{kinds, models, max_wait}；何もなければ 204。ジョブにはリースと claim_token が付き、以降そのジョブに対する書き込みはすべてこの claim_token を返送する必要があります。 |
| POST | `/api/workers/state` | bearer | `jobs:execute` | role | — | プル型ワーカーが自分の状態を報告する：{state} — ready、busy、paused のいずれか。ジョブを保持していないワーカーが使える唯一の経路です：停止中のホストは取得を止めており、ハートビートを送るジョブも持たないため、これが無ければその沈黙を障害と区別できません。`state` は claim とハートビートでも受け付けるので、通常のループに追加のリクエストは不要です。state を指定しない呼び出しは、保存済みの状態をそのまま残します。 |
| GET | `/api/workers/token` | bearer | `jobs:execute` | role | — | このワーカー自身の資格情報の状態（issue #60）：{expires_at, rotate, overlap_seconds, ttl_seconds}。`rotate` はプラットフォーム側の判断であり、どのワーカーも同じ判断を行い、フリートを再デプロイせずに猶予期間を変更できます。ワーカーはこれを定期的に確認し、この真偽値ひとつに従って動作します。claim のフィールドではなく読み取り専用の経路である理由は、待機中のワーカーの claim は 204 を返し本文を持たないためです — 仕事がないまま今夜トークンが失効するホストこそ、知らせる必要のある相手です。 |
| POST | `/api/workers/token` | bearer | `jobs:execute` | role | — | このワーカーが保持しているトークンを次のトークンと交換する（issue #60）：{token, expires_at, overlap_seconds}。根拠はすでに保持している資格情報そのものであり、PULL-9 の読み取りや PULL-13 の書き込みと同じです。古いトークンは重複期間のあいだ有効なままなので、ワーカーは新しいトークンを使う前に必ず永続化しなければなりません — 永続化できないワーカーはローテーションしてはいけません。さもなければ重複期間の終了時に停止します。5 分以内に 2 回ローテーションすると Retry-After 付きの 429 になります。 |
| POST | `/api/workers/jobs/:id/heartbeat` | bearer | `jobs:execute` | role | — | このワーカーが保持するジョブのリースを延長する：{claim_token}、取得時に返されたトークン。トークンが無い、または古い場合は 409 になります。 |
| POST | `/api/workers/jobs/:id/complete` | bearer | `jobs:execute` | role | — | 結果を送信する：{result, claim_token}。現在のリース保持者であり、かつ claim_token が示す試行からのみ受け付けます（失効した試行は、それを置き換えた試行に結果を書き込めません）。種別ごとに検証されます。 |
| POST | `/api/workers/jobs/:id/fail` | bearer | `jobs:execute` | role | — | 失敗を報告する：{error, claim_token}。現在のリース保持者、かつその試行からのみ受け付けます。 |
| POST | `/api/workers/jobs/:id/release` | bearer | `jobs:execute` | role | — | 試行回数を消費せずにジョブを返却する（issue #61）：{claim_token, reason?} — busy、unsupported、shutdown のいずれか。それ以外は拒否せず `other` として記録する。ワーカーはすでにそのジョブを実行できないと申告しているためである。ジョブは直ちにキューへ戻り、他のワーカーはすぐに取得できる一方、返却したエグゼキュータには30秒間そのジョブを渡さない — これが返却ループの歯止めであり、試行回数を変えないこの経路では他に止めるものがない。10回を超えて返却された場合はジョブを失敗とし、返却したホストの名前を記録する：どのワーカーも実行しない作業には人の判断が必要である。 |
| POST | `/api/workers/jobs/:id/document` | bearer | `jobs:execute` | role | — | このジョブが指定したドキュメントを読む：{object, claim_token, version?, as?}。新しい認可コードは不要で、条件は3つ — 呼び出し元がこの試行を保持していること、オブジェクト ID がそのジョブ自身のペイロードに現れること、そして読み取りがそのジョブのユーザーとして行われること（公開範囲・付与・組織ゲートがすべて適用されます）。`as: "bytes"`（base64、上限は TMACH_MAX_UPLOAD）または `as: "text"` で、スキャンの場合は {text: null, reason: "needs-ocr"} を返します。 |
| POST | `/api/workers/jobs/:id/derive` | bearer | `jobs:execute` | role | — | このジョブが指定したドキュメントから派生した文書を書き込む（issue #62）：{source, key, bytes_b64, claim_token, content_type?, filename?}。上記の読み取りの書き込み版で、同じ3条件の下にある — 呼び出し元がこの試行を保持していること、`source` がそのジョブ自身のペイロードに現れること、そして書き込みがそのジョブのユーザーとして行われること（files:write、ストレージクォータ、組織ゲートがすべて適用される）。出力はソースの公開範囲を受け取り、次にその付与を継承する。派生としてマークされるため、オプトインしたトリガーがワーカー自身の出力で発火することはない。TMACH_MAX_UPLOAD が上限となる：ワーカーは正面玄関の上限を迂回する手段ではない。独立した put は意図的に存在しない — 何にも結び付かない出力は、ワーカートークンをチームのリポジトリへの鍵にしてしまうためである。 |
| GET | `/api/usage` | bearer | — | — | — | チームのクォータ指標を、使用量・上限・残量・期間のリセット時刻とともに返す。さらに `held` が、現在このチームのキュー内ジョブを保留している上限を示します（保留がなければ null）。 |
| POST | `/api/quota` | bearer | `quota:manage` | role | — | 呼び出し元チームのクォータ上限を設定する（次元、上限、ウィンドウ）。必要な権限は `instance:manage` ではなく `quota:manage` です（issue #113）: チームのオーナーが自チームの上限を設定でき、組織管理者も設定できます。チームがいくら要求しても会社自身の上限が依然として効く（受け入れ判定は組織の判断を先に取る）ためです。チームの ADMIN は意図的にこの権限を持ちません — 支出はオーナーの判断です。 |
| GET | `/api/tools` | bearer | — | — | — | 登録済みのツールとその権限、ソースおよびチーム別に有効化された状態。 |
| POST | `/api/tokens` | bearer | `settings:manage` | role | — | API トークンを発行する。任意でスコープと ttl（秒。既定は90日；長寿命のマシントークンには "never"）を指定；生のトークンは一度だけ表示されます。 |
| GET | `/api/tokens` | bearer | `settings:manage` | role | — | チームのAPIトークン |
| DELETE | `/api/tokens/:id` | bearer | `settings:manage` | role | — | API トークンを失効させる。 |
| GET | `/api/search` | bearer | — | — | `search` | ノート、リポジトリオブジェクト（キー、ファイル名、抽出テキスト）、知識グラフのエンティティを検索する；各行は can? でフィルタ；?scope=org は org_reader 向けに会社内のチームにわたります；?semantic=1 は意味の近い文章（パッセージ）も返します。これには埋め込みリクエストの費用がかかり、chat:use が必要です。 |
| GET | `/api/webhooks` | bearer | `webhooks:manage` | role | — | チームの送信 Webhook 購読の一覧。あわせて購読がフィルタに使えるイベント名の閉じたリストと、デッドレターになるまでの配信試行回数を返します。シークレットが一覧に含まれることはありません。 |
| POST | `/api/webhooks` | bearer | `webhooks:manage` | role | — | イベントを購読する: `url`（http(s)）と `events` — `"*"` または `GET /api/webhooks` が示す名前のカンマ区切り部分集合。未知のイベント名は保存されずに拒否されます。何も発火しない購読が黙って存在する方が、拒否されるより悪いからです。署名シークレットは応答に含まれ、一度だけ表示されます。置き換えるにはローテーションしてください。 |
| GET | `/api/webhooks/:id` | bearer | `webhooks:manage` | role | — | 購読 1 件。他チームの ID は 403 ではなく 404 になります。 |
| PATCH | `/api/webhooks/:id` | bearer | `webhooks:manage` | role | — | `url`、`events`、`active`、`description` を変更する。`{"rotate": true}` で新しい署名シークレットを発行します — 一度だけ表示され、以前のシークレットは直ちに何も署名しなくなります。検証は変更後の購読に対して行われるため、パッチで作成できない状態に到達することはありません。 |
| DELETE | `/api/webhooks/:id` | bearer | `webhooks:manage` | role | — | 購読とその配信履歴を削除する。監査エントリは残ります。 |
| POST | `/api/webhooks/:id/ping` | bearer | `webhooks:manage` | role | — | この購読に `ping` イベントを今すぐ同期的に配信し、その結果を返す。実際のイベントが依存する前に、受信側の署名検証を確認する手段です。購読が無効、または `ping` を購読していない場合は 409 で拒否されます。 |
| GET | `/api/webhooks/:id/deliveries` | bearer | `webhooks:manage` | role | — | この購読の配信試行を新しい順に返す: 状態（`pending`/`delivered`/`dead`）、試行回数、最後の応答コード、最後のエラー、レイテンシ、次回試行予定。`?status=dead` がデッドレター一覧です。 |
| POST | `/api/deliveries/:id/redeliver` | bearer | `webhooks:manage` | role | — | デッドまたは配信済みのイベントを再送する。試行回数はリセットされます — 再送を選んだ運用者は判断を下しており、10 回のうち既に消費された 1 回分しか残っていなければこの操作は役に立ちません。配信 ID は変わらないため、すでに適用した受信側は冪等キーとして認識できます。 |
| GET | `/api/email-transport` | bearer | `instance:read` | role | — | このインスタンスのメール送信経路、暗号化モードの固定された一覧、および通知カテゴリ。パスワードは読み取りに含まれません。`has_password` が保存の有無を示します。`null` は送信経路が未設定であることを意味し、これがメールを既定で無効にしている仕組みです。キューにも積まれず、何も送信されません。 |
| PUT | `/api/email-transport` | bearer | `instance:manage` | role | — | 送信経路を設定します: `host`、`port`、`security`（`none`/`starttls`/`tls`）、`from_address`。任意で `username`、`password`、`from_name`、`base_url`、`active`。文書全体の書き込みなので、維持したい項目はすべて送ってください。`host`、`port`、`from_address` だけを載せたリクエストは `from_name` と `base_url` を消去し、`base_url` を失うとそれ以降すべての通知のリンクが黙って機能しなくなります。例外はパスワードだけです。省略すると保存済みのものがそのまま残ります。呼び出し元が読み戻せない唯一の項目であり、したがって往復させられないからです。明示的な null は消去します。`base_url` はこのコンソール自身の外部URLで、通知のリンクを機能させるものです。推測はできません。Hostヘッダは呼び出し元のものであり、通知はリクエストのない定期処理が組み立てるからです。暗号化モードはポートから推測せず保存します。587で暗黙TLS、465でSTARTTLSという構成はどちらも実在し、推測を誤ると応答が返らない形で失敗します。 |
| DELETE | `/api/email-transport` | bearer | `instance:manage` | role | — | 送信経路を完全に削除します。インスタンスの出荷時の状態に戻す唯一の方法です。`active: false` は依然として設定済みの送信経路だからです。 |
| POST | `/api/email-transport/test` | bearer | `instance:manage` | role | — | `to` 宛に1通を、いますぐ同期的に送信し、結果を返します。テストできない送信経路は誰も信頼できず、パスワードを入力したばかりのオペレーターは、誰かの通知がそれに依存する前に結果を知る必要があります。リレーが拒否した場合でも200を返します。テストは実行されたのであり、リレーが応答したかどうかは本文にあります。502を返せば、このインスタンスが他者の失敗を自らのものとして主張することになります。結果は送信経路と、決着済みの配送行の両方に記録されるため、失敗したテストは消えてしまうトーストではなく、リレー自身の言葉が付いた不達として残ります。 |
| GET | `/api/email-inbound` | bearer | `instance:read` | role | — | 受信メールボックスを返します: モード（`none` または `imap`）、2 つの消費側スイッチ、保存済みの UID 位置、最後のポーリングとそのエラー、および閉じた語彙。コンソールのカードがコアの所有する一覧の複製を持たないよう、語彙は行と並べて返します。パスワードはこの応答に含まれません。 |
| PUT | `/api/email-inbound` | bearer | `instance:manage` | role | — | 受信メールボックスを文書全体として設定します: {mode, host?, port?, security?, username?, password?, folder?, consumers?, active?}。パスワードを省略すると保存済みのものはそのまま残るので、フォルダの変更が認証情報を黙って消すことはありません。`active` を省略した場合も同じ理由で保存済みの値が残ります。省略された文書が動作中のポーラーを停止させてはならないからです。誰も読まない間に届いたメールは、気づかれないまま失われる唯一の障害です。停止するには `active: false` を送ります。`consumers` は `{bounces, messages}` で、どちらも既定は無効です。無効な消費側は実行されません。バウンスを読まない設定が返信トークンを使うことはなく、返信を読まない設定が連絡先を抑止することもありません。 |
| DELETE | `/api/email-inbound` | bearer | `instance:manage` | role | — | 受信メールボックスを削除します。インスタンスの初期状態に戻る唯一の方法です。`active: false` を指定した `PUT` でも、設定済みのメールボックスは残ります。 |
| GET | `/api/email-notify` | bearer | `instance:read` | role | — | このインスタンスが送る通知カテゴリ、固定されたカテゴリ一覧、各カテゴリが対象とするイベント、および呼び出し元にとっての解決結果。この層では不在は無効を意味します。機能スイッチとは異なる点です。通知はインスタンスが人にメールを送るかどうかを決めるものであり、これまでの挙動は「送らない」だったからです。そのためオペレーターが送るカテゴリを指定します。 |
| PUT | `/api/email-notify` | bearer | `instance:manage` | role | — | このインスタンスが送るカテゴリを、文書全体として設定します（`{"workflows": true}`）。この階層にはカテゴリ単位のルートがないため、維持したいカテゴリをすべて送ってください。変更したスイッチだけを載せたリクエストは、残りを黙って消去します。未知のカテゴリは保存せず拒否します。 |
| GET | `/api/org/email-notify` | bearer | `org:read` | role | — | この会社が自社の利用者向けに無効にしたカテゴリと、インスタンスの文書（読み取り専用）。組織は厳しくすることはできても緩めることはできません。会社の管理者がインスタンスで有効になっていないものを有効にすることはできないため、そこに提示できるものはありません。 |
| PUT | `/api/org/email-notify` | bearer | `org:manage` | role | — | この会社向けにカテゴリを無効にします（`{"documents": false}`）。意味を持つのは `false` のみです。不在は「この層は反対しない」という意味です。 |
| GET | `/api/email-prefs` | bearer | — | — | — | 呼び出し元自身の通知先アドレスとカテゴリごとの選択です。本人の行なので権限は不要です。無効なカテゴリには `disabled_by` が付き、それを決めた層（`instance`、`org`、`user`）を示します。「なぜ届かないのか」に対して、3つの文書を手で突き合わせてくれという答えは答えになっていないからです。 |
| PUT | `/api/email-prefs` | bearer | — | — | — | 呼び出し元について1つのカテゴリを有効・無効にします: `category` と `enabled`。上位のすべての層が許可しているカテゴリであっても、各自が無効にすることは常にできます。その選択は上位の層が再び有効にされても残ります。オプトアウトは継続的な指示だからです。インスタンスより下の層が有効にすることはできません。有効化は肯定の値を保存するのではなく行を削除します。不在がすでに「反対していない」を意味するからです。 |
| PUT | `/api/email-address` | bearer | — | — | — | `address` を呼び出し元の通知先アドレスとして申請します。応答があるまで使用されません。このプラットフォームが未確認のアドレスに送る唯一のメッセージがここで送られ、トークンはこの応答ではなくそのメッセージに入っています。応答で返せば、アドレスを設定できる者が受信箱を持たずに確認できてしまうからです。確認済みで機能しているアドレスは、新しいアドレスが確認されるまでそのまま残ります。打ち間違いで誰かが沈黙させられないようにするためです。インスタンスに送信経路がない場合 `queued` は false になり、成功を報告する代わりに注記がその旨を伝えます。 |
| DELETE | `/api/email-address` | bearer | — | — | — | 呼び出し元のアドレスを削除し、保留中の確認を取り下げます。メールは即座に止まります。「アドレスは残したままメールを止める」はここには意図的にありません。それはカテゴリごとの設定の役目であり、1つのことを言う方法が2つあると両者は食い違っていくからです。 |
| POST | `/api/email-address/verify` | bearer | — | — | — | メッセージに入っている `token` でアドレスを確認します。意図して認証を必要とします。素直な形はリンク上の未認証GETですが、このプラットフォームはGETが何も変更しないようにクッキーなしのJSON APIを保ってきました。そこでリンクはコンソールを開き、コンソールが呼び出し元のベアラとともにトークンを送ります。したがってトークンを持っているだけでは足りず、申請したアカウントであることが必要です。不正なトークンと期限切れのトークンは同じ答えになります。あるトークンがかつて実在したかどうかは、推測を手にしている者に答えるべき問いではないからです。 |
| GET | `/api/email-deliveries` | bearer | `webhooks:manage` | role | — | チームのメール配送を新しい順に返します: 宛先、カテゴリ、イベント、状態（`pending`/`sent`/`dead`）、試行回数、リレーの直近の応答、次回試行の予定。`?status=dead` が不達一覧です。本文は一覧に含まれません。不達一覧は「何が失敗していて、なぜか」に答えるものであり、メッセージ本文が並んだページはそれではないからです。どのチームにも属さない2種類の事務的メッセージ（確認と送信経路テスト）は、構造上ここには現れません。オペレーターの視点は `GET /api/admin/email-deliveries` です。 |
| GET | `/api/email-deliveries/:id` | bearer | `webhooks:manage` | role | — | 1件の配送を、送信されるとおりのメッセージ付きで返します。「送ったものをそのまま見せてほしい」場合向けです。他チームのidは403ではなく404です。 |
| POST | `/api/email-deliveries/:id/redeliver` | bearer | `webhooks:manage` | role | — | 不達をもう一度送ります。試行回数はリセットされます。再送するオペレーターは判断を下したのであり、10回のうちすでに使われた1回だけを渡してもその操作は役に立たないからです。配送idは変わらないため Message-ID も同じで、すでに受け付けたリレーはそれを認識します。 |
| GET | `/api/admin/email-deliveries` | bearer | `instance:read` | role | — | インスタンス上のすべてのメール配送を新しい順に返します。どのチームにも属さない2種類の事務的メッセージ（確認と送信経路テスト）も含みます。`?status=dead` はオペレーターが見る不達一覧です。`:manage` ではなく `instance:read` なので、監視用の資格情報はリレーのパスワードを書き換えられないままメールの失敗を把握できます。 |
| GET | `/api/admin/email-deliveries/:id` | bearer | `instance:read` | role | — | インスタンス上の1件の配送を、送信されるとおりのメッセージ付きで返します。事務的メッセージはチームを持たないため、ここからのみ参照できます。 |
| POST | `/api/admin/email-deliveries/:id/redeliver` | bearer | `instance:manage` | role | — | どのチームにも属さないものを含め、任意の不達を再送します。`:read` ではなく `instance:manage` です。これは書き込みであり、そこが #124 の分割の要点です。 |
| GET | `/api/feeds` | bearer | `feeds:manage` | role | — | チームに設定された外部フィードの一覧。あわせて、このビルドが取得できるフィード種別の閉じたリストと、資格情報の提示方法を返します。シークレットが読み取りに含まれることはありません。行が返すのは `has_secret` で、`polling` はこのフィードを定期的に取得する仕組みがまだあるかどうかを示します。 |
| POST | `/api/feeds` | bearer | `feeds:manage` | role | — | フィードを設定します。`slug`（取得した項目が置かれるキー接頭辞）、`kind`、`url`、必要に応じて `auth` とその `secret`（`bearer`、`header`、`query`）。`query` を許しているのは、実際の取得元の多くがその方式で認証するためで、拒否してもトークンが暗号化されないまま URL に書かれるだけです。シークレットは保存時に封印され、`telemachus-secrets rewrap` で鍵を更新できます。`user_id` は取得が代理するチームメンバーで、既定では呼び出し元です。チーム外のユーザーは拒否されます — フィードがその人を代理することはできません。 |
| GET | `/api/feeds/:id` | bearer | `feeds:manage` | role | — | フィード 1 件。他チームの ID は 403 ではなく 404 になります。 |
| PATCH | `/api/feeds/:id` | bearer | `feeds:manage` | role | — | `slug`、`name`、`kind`、`url`、`auth`、`auth_name`、`secret`、`user_id`、`active` のいずれかを変更します。フィードとして妥当かを同じ基準で検証するため、作成では到達できない状態に変更で至ることはありません。シークレットを添えた同じリクエストで `bearer` に切り替えるのは受け付けられ、添えずに切り替えるのは拒否されます。`secret` に `null` を指定すると保存された資格情報を消去します。 |
| DELETE | `/api/feeds/:id` | bearer | `feeds:manage` | role | — | フィードの設定を削除します。すでに取得済みの項目は通常のリポジトリ文書であり、影響を受けません — フィードの削除は、その項目の取り消しではありません。 |
| POST | `/api/feeds/:id/probe` | bearer | `feeds:manage` | role | — | フィードの URL を、その資格情報を用いて、いま 1 回だけ取得し、結果を返します。ステータス、本文が JSON として解釈できたか、返ってきたバイト数です。保存されるのは結果だけで、文書は作成されません。そのため設定中に実行しても安全です。資格情報が誤っていれば、定期実行の沈黙ではなく取得元自身の 401 としてここに現れます。記録されるエラーはホスト、パス、ステータスコードを示し、クエリ文字列・ヘッダー・本文を含むことはありません。 |
| POST | `/api/feeds/:id/poll` | bearer | `feeds:manage` | role | — | フィードをいま同期的に取得し、返ってきた項目を `feeds/<slug>/<external-id>.json` の下にリポジトリ・オブジェクトとして保存します。本体は項目自身のペイロード、項目のタイトルはバージョンのファイル名に入るため、検索できます。応答は実行内容そのものです。要求した回数、見つけた項目数、作成・更新・変更なし・スキップの件数、そして進めたカーソルです。変更のない項目は新しいバージョンを書きません（重複判定のハッシュは、このインスタンスが保存するバイト列に対するものであり、取得元の `updated_at` に対するものではありません）。カーソルは実際に保存できた項目の分だけ進むので、拒否された書き込みはスキップされず次回もう一度読まれます。リクエストスレッド上で動くため、取得は 10 回までに制限されます。定期実行の取得は同じ処理をジョブとして行い、そちらではリースとキャンセルが効きます。このビルドが probe はできても poll できない種類、フィードの実行ユーザーがチームから外れている場合、項目のフィールドがチームに定義できる 40 個を超える場合は 400 です。`feed.fetches` は項目ごとではなくリクエストごとに計上されます。この枠は、このインスタンスと同じくらい取得元のレート制限を守るためのものです。 |
| GET | `/api/research` | bearer | `research:use` | role | — | チームがブックマークした URL の一覧。貼り付けられたままの URL と正規化された形、保存された文書のキーと ID、直近の取得結果（ステータス、コンテントタイプ、ダイジェスト、バイト数）、および最後に成功した時刻を返す。`archived` は行の背後に文書があるかどうかから導出され、保存はされない。取得の失敗はホスト、パス、ステータスとして記録される — クエリ文字列、ヘッダー、本文は決して含まない。 |
| POST | `/api/research` | bearer | `research:use` | role | — | URL をブックマークし、その先のページを保存する。`url` を指定し、任意で `title` と `note` を添える。バイト列は `research/<host>/<slug>-<id8>` のリポジトリ文書になるので、可視性、共有、キーワード検索、`?semantic=1`、保持ポリシー、カスケード削除がそのまま適用され、追加の作業は要らない。`fetch: false` を指定しない限り取得はその場で行われる — #191 の動機はリンクが朽ちることであり、ページを一度も読んでいないブックマークは何のブックマークでもない。**取得が失敗しても行は残り**、その理由が記録される。サイトが落ちているときでもブックマークは残り、後から取得をやり直せる。同一性は正規化された URL（スキームとホストを小文字化し、既定ポートとフラグメントを落とし、それ以外は何も正規化しない）で判定し、重複は既存行への収束ではなく 409 を返す。URL に資格情報が含まれていれば拒否する。ブックマークは公開ページであり、この行には資格情報を置く場所がない — 資格情報を要するページはフィードである。取得の送信ポリシーは `'untrusted` で、運用者であってもそれ以外を要求する方法はないため、プライベートアドレス空間は名指しで拒否される。 |
| POST | `/api/research/ask` | bearer | `research:use` | role | — | チームがブックマークしたページから質問に答える: `question`。検索対象はアーカイブされたページの埋め込み済みの文章で、他のすべての読み取りと同じ文書ごとの `can?` を通り、ブックマークが所有する文書だけが提示される — `research/` フォルダは検索範囲を絞るだけで、文書をブックマークにはしない。回答は番号で引用し、各引用はブックマーク、その URL、引用したアーカイブの「版」とその取得時刻を示すため、元のページが変わった後でも、引用されたバイトそのものを開ける。引用の規則はアプリ内ヘルプと同じ: モデルを呼ぶ前のスコアの下限、提示されていない文章への引用は除かれて `invented_citations` に挙げられ、示されたすべての文章を引用した回答は何も引用していないとみなされる。答えられないときは `reason` が理由を示す: `unconfigured`(埋め込みモデルがない)、`empty`(埋め込み済みのブックマークのページがまだない)、`nothing-relevant`、`no-model`(文章は返るが回答は作られない)、`uncited` または `unfocused`。質問を埋め込んでから回答するため `chat:use` も必要: 1 リクエストと生成のトークンを `ai.tokens.total` に計上し、何かを消費する前に確認する。 |
| GET | `/api/research/refetch` | bearer | `research:use` | role | — | このチームのブックマークを定期的に再取得するかどうかと、その方法。`enabled` と、有効な場合は `every_seconds`、次回と前回の実行時刻を返す。適用される上限も返す — 最短の間隔、1 回の実行で取得するブックマーク数、ホストごとの待ち時間と上限。チームが有効にしない限り無効であり、`enabled` は実際に起動するスケジュールから読み取るため、何も動いていないのに有効と表示されることはない。 |
| PUT | `/api/research/refetch` | bearer | `jobs:schedule` | role | — | 定期的な再取得を有効にする、調整する、または無効にする: `every_seconds`、無効にするには `null`。各実行は、最後の取得がその間隔以上前のブックマークを古い順に、1 回の実行あたり決まった数まで取得する。同じホストへの 2 つのリクエストの間は待ち、1 回の実行で 1 つのホストに送るのは数件までとする。リクエストは条件付きなので、変更のないページは相手のサイトに 304 を返させるだけで済み、内容が同じであれば新しいバージョンは書き込まない。各取得はそのブックマーク自身のユーザーとして行い、手動の取得と同じ信頼されない外向き通信として扱い、送信前に `research.fetches` に計上する。予算を使い切ると実行は止まる。最短の間隔は 1 時間。`robots.txt` は参照しない。 |
| GET | `/api/research/:id` | bearer | `research:use` | role | — | ブックマーク 1 件。他チームの ID は 403 ではなく 404 を返す。 |
| DELETE | `/api/research/:id` | bearer | `research:use` | role | — | ブックマークを忘れる。**保存された文書には手を触れない** — ブックマークの削除はページの撤回ではなく、フィードの削除がその取り込み項目の撤回ではないのと同じである。バイト列まで消したい場合は文書を削除する。カスケード、ブロブの解放、ストレージの払い戻しはそちらにある。 |
| GET | `/api/research/:id/entities` | bearer | `research:use` | role | — | ブックマークのアーカイブページに出てくるナレッジグラフのエンティティと、それぞれの言及回数を返します。ページには独自の公開範囲があるため、`research:use` に加えて、呼び出し元がそのページを読めるかどうかも確認します。ページがまだない場合 `reason` は `not-archived`、呼び出し元が読めない場合は `unreadable` になり、それ以外では含まれません。`extracted` は現在のバージョンが Index Knowledge を通ったかどうかを示し、空のリストが「何も見つからなかった」のか「まだ読まれていない」のかを区別します。 |
| GET | `/api/research/:id/notes` | bearer | `research:use` | role | — | `[[bookmark:…]]` リンクで、ID または正規化した形が同じ URL によってこのブックマークを引用しているノート。呼び出し元が読めるノートだけが一覧され、それ以外は数にも含まれません。 |
| POST | `/api/research/:id/fetch` | bearer | `research:use` | role | — | ページをもう一度、いま取得し、**同じキーの新しいバージョン**として保存する。これが永続性への答えのすべてである。ブロブは SHA-256 で参照され、オブジェクトはバージョンの連なりなので、過去のどの取得のバイト列も参照可能なまま残り、「ブックマークした時点でこのページは何と書いていたか」はバージョンの読み出しになる。同一のバイト列は同じブロブに重複排除されるため、安定したページの再取得はバージョン行 1 件で済み、ストレージは増えない。どちらになったかは `unchanged` が示し、この取得の前に保持していたダイジェストと比較して判定される。キーは最初の取得時に一度だけ構成され、以後ずっと再利用される — 後に PDF を返すようになったページは、既に持っているキーの下の新しいバージョンになる。二つ目のアーカイブを作れば、最初のものと差分を取れる者は誰もいなくなる。`research.fetches` は**リクエスト単位**で、かつ**リクエストの前に**課される。応答しない、あるいは拒否するソースであっても、かかった分は支払われる。成功だけを計上すれば、失敗し続けるブックマークが他人のサイトを叩き続けても無料になってしまう。 |
| GET | `/api/audit` | bearer | `settings:manage` | role | — | チームの最近の監査イベント。 |
| GET | `/api/model-requests` | bearer | `audit:read` | role | — | チームのモデルリクエストの記録。エグゼキュータ、送信経路、モデル、バックエンドのホスト、このマシンの外へ出たかどうか、コンテンツのログ保存について申告された内容、プロンプトの鍵付きダイジェスト、トークン数、チャットか埋め込みかの別、処理したジョブ、結果を返します。プロンプト本文は決して含みません。プル・ワーカーが処理した呼び出しは、job_id で結合できる2行を残します。ジョブを積んだルートが待ち側から1行を書き、そのミリ秒はキューの待ち時間を含みます。ワーカーの完了が、ジョブ自身の開始時刻から、ワーカーが報告したトークン数で別の1行を書きます。job_id はプッシュまたはストリームの呼び出しでは null で、この列ができる前に書かれた行でも null です。`?executor=` で絞り込み、`?limit=` と `?offset=` でページ送りします。 |
| POST | `/api/jobs` | bearer | `chat:use` | role | — | 登録された種類のスケジューラジョブをキューイングします。 |
| GET | `/api/jobs` | bearer | — | — | — | チームのジョブを新しい順に返す。プラットフォームが保留しているキュー内ジョブには `waiting` が付きます — {reason: "quota"\|"concurrency", …}。何も保留しておらず空きワーカーを待っているだけの場合、このキーはありません。 |
| POST | `/api/jobs/:id/cancel` | bearer | — | — | — | ジョブをキャンセルする。自分のものであればキュー内でも実行中でも可能で、他人のものには jobs:cancel が必要です。キュー内のジョブは直ちにキャンセルされ、実行中のジョブは `canceling` に移ります — 結果は即座に破棄され、ハンドラが実際に停止した時点でチームの同時実行枠が解放されます。 |
| DELETE | `/api/jobs/:id/content` | bearer | — | — | — | 確定済みジョブのペイロードと結果を削除し、行自体は保持します。自分のジョブは常に可能で、他人のジョブには jobs:purge が必要です。`infer.chat` や文書パイプラインではペイロードが文書本文そのもの、結果がモデルの応答にあたるため、削除要求に応じる呼び出し側が必要とする操作です。queued・running・canceling のジョブでは拒否されます（ペイロードはハンドラがこれから読む入力のため、まずキャンセルしてください）。ステータス・時刻・試行回数・監査記録はすべて残り、ジョブには `purged_at` が報告されるので、空のペイロードと削除済みのペイロードを区別できます。 |
| GET | `/api/jobs/:id` | bearer | — | — | — | 1件のジョブと、その結果またはエラー。プラットフォームが保留している場合は `waiting` も含みます（GET /api/jobs を参照）。 |
| GET | `/api/schedules` | bearer | `jobs:schedule` | role | — | チームのジョブスケジュールを次回実行が近い順に返す。各行には実行方式（cadence）、プリンシパル、最後に実行した時刻と投入したジョブ、さらに `skipped` と `last_skip_reason` が含まれます — プラットフォームが見送ったティックで、理由は前回の実行が終わっていなかった（`overrun`）か、その現地時刻が時計の繰り上げで存在しなかった（`dst-gap`）かです。`cadences` はこのビルドが受け付ける 3 種類を示します。 |
| POST | `/api/schedules` | bearer | `jobs:schedule` | role | — | ジョブスケジュールを作成する。`kind`（登録済みのジョブ種別）と実行方式が必須です。`interval` は `interval_seconds`（60 秒以上）、`daily` と `weekly` は `at_minute`（現地時刻の 0〜1439 分）と `timezone`（省略時は呼び出し元のゾーン）、`weekly` はさらに `days_of_week`（0〜6 のカンマ区切り集合、日曜が 0）を使います。`payload`、`requirements`、`priority`、`name`、`paused` は任意です。最初の実行が即時になることはありません。タイムゾーンは実行時に所有者から解決するのではなくスケジュール自身に保存されます: スケジュールは恒久的な指示であり、作成者が移動してプロフィールを変更したときに「朝会前の 7:00」が他の全員にとって黙って動いてはならないからです。スケジュールは呼び出し元として実行され、投入されるジョブはその権限を使います。未登録の種別は、実行できない仕事を永久に投入し続ける前にここで拒否されます。 |
| GET | `/api/schedules/:id` | bearer | `jobs:schedule` | role | — | ジョブスケジュール 1 件。他チームの ID は 403 ではなく 404 になります。 |
| PATCH | `/api/schedules/:id` | bearer | `jobs:schedule` | role | — | スケジュールを調整する: `cadence`、`interval_seconds`、`at_minute`、`days_of_week`、`timezone`、`paused`、`payload`、`priority`、`name`。検証は変更後の状態に対して行われるため、`daily` への切り替えと `at_minute` を同じリクエストで送るのは受け付けられ、`at_minute` なしの切り替えは拒否されます — パッチで作成できない状態に到達することはありません。実行タイミングに関わる変更は次回実行を再計算します。古い時刻で一度実行してから編集に従う、という挙動にはなりません。プリンシパルは変更できません: タイマーが誰の権限を使うかを変えることは編集ではなく新しいスケジュールです。一時停止を解除すると、見送ったティックをまとめて実行するのではなく次回実行が先に進みます。 |
| DELETE | `/api/schedules/:id` | bearer | `jobs:schedule` | role | — | ジョブスケジュールを削除する。すでに投入されたジョブは通常のジョブであり、影響を受けません。 |
| DELETE | `/api/repo` | bearer | `files:delete` | resource | — | `?prefix=` 配下のすべてのオブジェクトを削除し、各オブジェクトの派生物にもカスケードします（#86）。既定はドライランです。`confirm=1` がなければ何も削除せず、削除対象となる件数・バイト数・ID を返します。プレフィックスが空または未指定の場合は「チームの全オブジェクト」とは解釈せず拒否します。`?cascade=0` は列挙されたオブジェクトのみを削除し、派生物は残します。対象は呼び出し側自身の一覧取得を通じて決まるため、可視性・共有・組織ゲートは `GET /api/repo?prefix=` と同一に適用され、削除ごとにオブジェクト単位の権限確認が再実行されます。 |
| GET | `/api/repo` | bearer | `files:read` | role | — | リポジトリのオブジェクトを ?prefix= で一覧（ページング対応）。?shared=1 は、呼び出し元が有効な権限付与を持ち、かつ所有していないものだけを一覧します。?scope=org は会社内のすべてのチームにまたがります（TEN-2h）。?attr=key:value はチーム定義のメタデータが一致するものに絞り込みます（繰り返し指定可、LAY-4）。?immediate=1 はサブツリー全体ではなく、プレフィックスの直下にあるものだけを一覧します。`folders` はプレフィックスの直下にあるパスを返します。実在するキーから導出され、呼び出し元が読めるものだけに絞られます。?shared=1 では権限付与がツリー構造を持たないため返されません（#239）。 |
| POST | `/api/repo-obj/:id/share` | bearer | `files:manage` | resource | — | 組織内のユーザーまたはチームと共有する：{principal_type, principal_id, capability: view\|edit\|manage, expires_at?}。{user_id} は従来どおり view を意味します。 |
| POST | `/api/repo-obj/:id/unshare` | bearer | `files:manage` | resource | — | プリンシパルがそのオブジェクトに持つすべての権限付与を取り消す。 |
| GET | `/api/repo-obj/:id/grants` | bearer | `files:manage` | resource | — | 1つのプリンシパルにつき1行: 能力、権限、授与者、期限、期限切れ |
| GET | `/api/repo-obj/:id/derivations` | bearer | `files:read` | resource | — | 由来: 文書がどの実行とステップから派生したか |
| GET | `/api/repo-fields` | bearer | `files:read` | role | — | チームのオブジェクトメタデータ項目：ドキュメントに付与できる情報（プロジェクト、場所、期間、ステータスなど）。検証は required / digits / minlength / maxlength のみで、正規表現は使いません。 |
| PUT | `/api/repo-fields` | bearer | `settings:manage` | role | — | チームのオブジェクトメタデータ項目を定義する：{fields: [{key, label, required?, digits?, minlength?, maxlength?, help?}]}。項目の追加にマイグレーションは不要です。 |
| PATCH | `/api/repo-obj/:id/attributes` | bearer | `files:read` | resource | — | ドキュメントにチーム定義のメタデータを設定する：{attributes: {key: value}}。そのドキュメントに対する files:write が必要です。チームが定義していないキーは保存されずに拒否され、空の値は設定を解除します。 |
| GET | `/api/repo-obj/:id/spans` | bearer | `files:read` | resource | — | 抽出したテキストの出典：各断片のページと領域（LAY-5）。?at=<文字オフセット> を付けると、その位置を含む範囲だけを返します。抽出した値から、それが読み取られた箇所へレビュー担当者が辿るための仕組みです。 |
| GET | `/api/repo-obj/:id/form-fields` | bearer | `files:read` | resource | — | PDF が持つ AcroForm フィールド — 名前、種類、現在の値、選択フィールドならその選択肢 — を返します。`doc_fill_form` に値を送る前に呼び出し側が必要とするものです（#88 要件 2）。フォームではない文書は空のリストを返します。それがフォームかどうかがまさに問われていることだからです。pdfcpu のない環境では 501 を返します。問い自体は正しく、このインスタンスが答えられないだけです。平坦化は別のバイナリによるものなので、`can_flatten` はここで `flatten: true` が機能するかどうかを示します。 |
| GET | `/api/repo-obj/:id/annotations` | bearer | `files:read` | resource | — | この文書に人が付けた領域の一覧（古い順）。既定では現在のバージョンのものを返します。すでに置き換えられたバイト列に対して描かれた領域は、いま画面に出ているものには当てはまらないためです。`?version=<id>` は特定のバージョンのもの、`?version=all` はすべてを返し、いずれも現在のバージョンに対する `stale` を伴います。`?review=<id>` はレビュー判断が引用した領域に絞り込みます。呼び出し元が読めない文書は 403 ではなく 404 になります。 |
| POST | `/api/repo-obj/:id/annotations` | bearer | `files:read` | resource | — | 場所を記録します。`kind`（`note` は `body` が必須、`highlight` は不要）に加えて、`page` を伴う 4 つの数値の `bbox`、抽出テキストへの `start`/`end` の文字範囲、またはその両方を指定します。**文書を読める人は誰でも注釈を付けられます** — レビューを任された専門家が持つのは `view` 権限であり、書き込めなければ注釈も付けられないのでは、レビューの場として成り立ちません。文書自体は何も変わらず、行には誰の所見かが記録されます。既定では現在のバージョンに紐づき、`version_id` にこの文書自身の別バージョンを指定できます。`review_id` はその領域をレビュー判断に結び付けます。 |
| GET | `/api/annotations/:id` | bearer | `files:read` | resource | — | 注釈 1 件。その行ではなく、付けられている文書に対して権限を判定します。 |
| PATCH | `/api/annotations/:id` | bearer | `files:read` | resource | — | 自分の注釈の `body`、`page`、`bbox`、`start`、`end` を変更します。**変更できるのは作成者だけです** — 他人の所見への訂正は、その書き換えではなく自分自身の注釈です（権限付与テーブルの「上書きではなく新しい記録」の原則、およびレビュー判断が最終であることと同じ考え方）。他人の注釈は 403 になります。リクエスト自体は正しく、その人が適切でないからです。注釈として妥当かを同じ基準で検証するため、作成では到達できない状態に変更で至ることはありません。 |
| DELETE | `/api/annotations/:id` | bearer | `files:read` | resource | — | 注釈を削除します。自分のものは作成した事実だけで削除できます。他人のものには文書に対する `files:manage` が必要で、これは文書に付随するものの管理責任にあたります（DSH-2 の原則）。これは意図的に、編集よりも弱い権限です — 編集は作成者以外にはできません。 |
| GET | `/api/repo-obj/:id/notes` | bearer | `files:read` | resource | — | `[[doc:…]]` リンクで、ID またはキーによってこのドキュメントを引用しているノート。呼び出し元が読めるノートだけが一覧され、それ以外は数にも含まれません。 |
| GET | `/api/repo-obj/:id/processing` | bearer | `files:read` | resource | — | 「処理履歴」：派生した文書、元の文書、そしてこの文書に触れたすべての実行。 |
| GET | `/api/admin/anchor` | bearer | `instance:read` | role | — | アンカーの状態（#66）：受領証の発行が設定されているか、受領証の署名に使う公開鍵、このインスタンスのシリーズ ID、受領証の総数、最新の連番とハッシュを返す。報告するのは「発行された」内容だけであり、「保管された」ことは決して述べない —— アンカーとなるのは外部に保管された写しであり、他者がそれを保持しているかどうかをプラットフォームは検証できない。 |
| POST | `/api/admin/anchor/emit` | bearer | `instance:manage` | role | — | アンカー受領証を直ちに発行する：監査チェーンを封印し、両方のチェーンのヘッド（チームごとのレビューチェーン、組織ごとの監査チェーン）を読み、その測定値を ML-DSA-87（TMACH_ANCHOR_PQ_KEY）で署名する。アンカー鍵が未設定の場合は 400。同時に 2 件発行しようとした場合は、再試行せず連番の一意インデックスで拒否する —— 分岐したシリーズは偽造と区別できないからである。 |
| GET | `/api/admin/anchor/receipts` | bearer | `instance:read` | role | — | アンカー受領証を新しい順に返す。`?since_seq=` を指定した場合は古い順。各受領証は署名対象となった正確なバイト列、その署名、署名に使われた公開鍵、連番、直前の受領証のハッシュを含む。`limit` の上限は 1000。 |
| GET | `/api/admin/anchor/export` | bearer | `instance:read` | role | — | アンカー受領証を JSONL（古い順）で返す。このインスタンスの信頼境界の外に保管するためのもの。`?since_seq=` は保管側がまだ持っていない分だけを要求するので、ファイルに追記できる。保管した写しは `racket cli/telemachus-anchor.rkt verify <file> --public-key <hex>` でオフライン検証する —— このサーバーもそのデータベースも必要としない。アンカーが意味を持つのは、まさにそのインスタンス自身が疑われている場合だからである。 |
| GET | `/api/admin/audit/verify` | bearer | `instance:read` | role | — | 1つの組織の監査ログのハッシュチェーンを検証し、最初に壊れたエントリを示す。 |
| GET | `/api/admin/audit/export` | bearer | `instance:manage` | role | — | 1つの組織の監査ログを日付範囲で JSONL として書き出す。チェーンのフィールドを含む。 |
| GET | `/api/repo-obj/:id/reads` | bearer | `files:read` | resource | — | この文書を誰がいつどこから読んだか：読み取り、署名付きリンクの発行と利用、拒否された試行を含む。 |
| GET | `/api/share-targets` | bearer | `files:read` | role | — | 文書を誰と共有できるか：チームのメンバーと組織内のチーム。 |
| POST | `/api/repo-obj/:id/visibility` | bearer | `files:manage` | resource | — | プライベート、チームまたは共有に設定します。 |
| GET | `/api/repo-obj/:id/content` | bearer | `files:read` | resource | — | バイト列をダウンロードする（履歴は ?version=）。型がインライン許可リストにない限り、添付ファイルとして nosniff 付きで返します。 |
| POST | `/api/repo-obj/:id/presign` | bearer | `files:read` | resource | — | 呼び出し元自身の最新の S3 キーで署名された、期限付きの事前署名 S3 URL。 |
| GET | `/api/repo-obj/:id/traces` | bearer | `files:read` | resource | — | オブジェクトに何が残っているか：バージョン、抽出テキスト、派生文書、派生関係の行、共有、残存するブロブ、そしてペイロードや結果がその ID をまだ含むジョブ。削除要求に対する検証用の読み取りです（#86）。「DELETE を呼んで 200 が返った」ことは証拠になりませんが、これは証拠になります。`audit` は報告されますが、ゼロにすべき痕跡ではありません。監査ログは消去後も意図的に残るものです。 |
| GET | `/api/repo-obj/:id` | bearer | `files:read` | resource | — | バージョン付きのオブジェクトメタデータ |
| DELETE | `/api/repo-obj/:id` | bearer | `files:delete` | resource | — | オブジェクトを削除します。バイト列は、同一組織内で参照が一切なくなった時点で解放されます（別バージョン、別オブジェクト、または進行中アップロードのステージ済みパート）。`?cascade=1` はそのオブジェクトから派生したすべて（抽出 JSON、記入済みフォーム、各翻訳）を再帰的に削除し、単一の監査対象操作として扱います。`?detach=1` を併用すると派生物は保持し、代わりに派生関係の行を削除するため、存在しないものを出自とする記録が残りません。`?dry_run=1` は削除対象を報告するだけで何も変更しません。カスケードは権限について全か無かです。削除権限のないオブジェクトがツリーに含まれる場合、操作全体を名前付きで拒否します。途中まで実行されたツリーは完了したツリーと区別できないためです。 |
| POST | `/api/uploads` | bearer | `files:write` | role | — | パートに分けて届くアップロードを開始します — アップロード中に録音あるいは生成されているもののためで、これが長いボイスノートを 40 MB の単一ボディなしに可能にします。`key` と、任意の `content_type` および `visibility` を取ります。キーは完了時ではなくここで検証されるため、クライアントは録音を送った後ではなく送る前に拒否されます。`upload_id`、パート数の上限、パートあたりのバイト上限を返します。 |
| GET | `/api/uploads/:id` | bearer | `files:write` | role | — | これまでに到着したもの: パート番号とそのサイズです。これは再開のための読み取りです — ここに挙がっているパートは、クライアントが再送しなくてよいものです。 |
| PUT | `/api/uploads/:id/parts/:n` | bearer | `files:write` | role | — | パート番号 `n`（1 以上）に、生のリクエストボディとして一つのチャンクを置きます。同じ番号への再試行はそれを置き換えます。これが番号を付ける理由です: リクエストが失敗したチャンクの代償はそのチャンクだけで、録音全体ではありません。各パートはそれ自身の内容アドレス付きブロブとして置かれ、到着時に storage.bytes に課金されるため、完了されないアップロードは無料ではなく使用量に見えます。中止または回収で返金されます。`TMACH_MAX_UPLOAD` が一つのパートの上限です。 |
| POST | `/api/uploads/:id/complete` | bearer | `files:write` | role | — | パートを昇順に組み立ててリポジトリオブジェクトにし、アップロードを完了します。クライアントは順序を指定しません — ストリーム取り込みには書き手が一人しかおらず昇順が順序そのものであり、一方 S3 の面はパートが並行して届くためリストを取らなければなりません。通常の `repo-put!` を通して書かれるので、オブジェクトはバージョン管理され、クォータが確認され、監査され、トリガーに評価されます。 |
| DELETE | `/api/uploads/:id` | bearer | `files:write` | role | — | アップロードを諦め、置かれたバイトを返金します。誰も完了しないアップロードは最新パートの時刻を基準に回収される（TMACH_UPLOAD_REAP_HOURS）ので、これは唯一の手段ではなく丁寧な手段です。 |
| PUT | `/api/repo/*key` | bearer | `files:write` | resource | — | 生のボディをキーにアップロードする（?filename=, ?visibility=）；既存のキーへの書き込みはバージョンを追加します。トリガーはここで評価されます。 |
| GET | `/api/s3/credentials` | bearer | — | — | — | 呼び出し元の S3 アクセスキー（シークレットは二度と表示されません）と、それを使うエンドポイント／バケット。 |
| POST | `/api/s3/credentials` | bearer | — | — | — | S3アクセスキーを発行し、オプションで範囲指定（トリガーが発生するプレフィックスに対してworkflows:runを追加します）。 |
| DELETE | `/api/s3/credentials/:id` | bearer | — | — | — | S3アクセスキーを無効にする；そのアクセスキーで署名されたプレシグナードリンクも無効になります。 |
| POST | `/api/workflows` | bearer | `workflows:write` | role | `workflows` | ワークフロー仕様を公開する（検証済み；未知のフィールドは拒否）；同じスラッグの再公開はバージョンを上げます。 |
| GET | `/api/workflows` | bearer | `workflows:read` | role | `workflows` | チームのワークフロー定義。プラグイン提供のものは初回参照時に実体化されます。 |
| GET | `/api/workflows/schema` | public | — | — | — | ワークフロー仕様フォーマット：バージョン、ステップ種類、バインディング参照、述語 |
| POST | `/api/workflows/:slug/run` | bearer | `workflows:run` | role | `workflows` | {input} で実行を開始する；宣言された入力は必須で型付きです。202 と実行を返します。 |
| GET | `/api/doc-triggers` | bearer | `workflows:read` | role | `workflows` | チームのアップロードトリガーと、チームの残り AI 予算。 |
| POST | `/api/doc-triggers` | bearer | `workflows:write` | role | `workflows` | トリガーを作成する: workflow_slug、match_prefix、match_types、match_attrs、input、fire_on_derived。`match_attrs` はオブジェクトメタデータのキーと値のオブジェクトで、そのすべてが一致する必要があります（完全一致のみ、`?attr=` と同じ語彙）。属性を指定したトリガーは、文書のメタデータが変化したときにも発火します — doc_classify が記録した種類がパイプラインを起動するのは、この仕組みです。 |
| GET | `/api/doc-triggers/:id` | bearer | `workflows:read` | resource | — | 1つのトリガーとその発火履歴（どのバージョン、どの実行、あるいはなぜ発火しなかったか）。 |
| PATCH | `/api/doc-triggers/:id` | bearer | `workflows:write` | resource | — | トリガーのフィールドを変更；存在しないフィールドはそのままにします。 |
| DELETE | `/api/doc-triggers/:id` | bearer | `workflows:write` | resource | — | トリガーとその履歴を削除します；開始した実行は残ります。 |
| GET | `/api/workflows/:slug` | bearer | `workflows:read` | resource | `workflows` | 1つのワークフロー定義とその仕様 |
| GET | `/api/runs` | bearer | `workflows:read` | role | `workflows` | チームの実行、新しい順。 |
| POST | `/api/runs/:id/cancel` | bearer | `workflows:run` | role | `workflows` | 実行を取消；既に実行中のステップが終了し、次のステップは開始しません。 |
| GET | `/api/runs/:id` | bearer | `workflows:read` | resource | `workflows` | 1つの実行とそのステップ、インプット、アウトプット、およびエラー |
| GET | `/api/reviews` | bearer | `reviews:read` | role | — | チームのレビューキュー、新しい順。?status=pending（既定）、decided、canceled、all。 |
| GET | `/api/reviews/stats` | bearer | `reviews:read` | role | — | AI の出力をレビュー担当者がそのまま承認した割合：ワークフローとステップごとの承認・差し戻し・却下の件数と、判断までの平均時間。別個の評価システムではなく、すでに記録済みの判断に対する集計です。?since=<エポックミリ秒> で期間を絞れます。 |
| GET | `/api/reviews/verify` | bearer | `audit:read` | role | — | チームの判断チェーンを再計算して検証し、保存されたハッシュが内容と一致しない最初の判断を示します。records の改ざんや中間の削除は検出しますが、テーブルに書き込める者による書き換えは検出できません（以降のリンクを再計算できるため）。それには外部のアンカーが必要です。 |
| GET | `/api/reviews/:id` | bearer | `reviews:read` | role | — | 1つのレビュー：対象、回答すべきチェックリスト、そして判断済みであればその内容。 |
| POST | `/api/reviews/:id/decide` | bearer | `reviews:decide` | role | — | レビューを判断する：{verdict: approve\|revise\|reject, rationale, answers}。差し戻しと却下には理由が必須です。ダブルチェック指定のレビューは作成者本人を拒否します。待機していた実行は、判定が示す分岐へ進んで再開します。 |
| GET | `/api/kg/entities` | bearer | `files:read` | role | — | ?q= と ?type= でエンティティを検索する；呼び出し元が読める言及を持つものだけ。 |
| GET | `/api/kg/guidance` | bearer | `files:read` | role | — | ナレッジグラフ抽出器へのチームのガイダンス `{text, max}` を返します。文書の中でどのエンティティと述語が重要かを述べたチーム自身の言葉で、抽出プロンプトの後に追加されます。チームに設定がない場合は空です。 |
| PUT | `/api/kg/guidance` | bearer | `settings:manage` | role | — | `{text}` からナレッジグラフ抽出器へのチームのガイダンスを設定します。最大 `max` 文字で、空のテキストは設定を消去します。モデルが探すものを方向づけますが、抽出器が受け入れる内容は変わりません。すでに抽出された文書は読み直されません。 |
| GET | `/api/kg/overview` | bearer | `files:read` | role | — | チームのグラフのうち最もつながりの多い部分を、エンティティをまだ選んでいないときの図のために、ノードとエッジとして返します。エンティティは関係の数で順位付けし、それぞれをつながっている範囲までたどります。`cap` 個のノードで打ち切り、打ち切った場合は `truncated` で知らせます。ノードとエッジは言及ルールに従ってのみ表示されます。 |
| GET | `/api/kg/entities/:id/graph` | bearer | `files:read` | resource | — | エンティティの近傍を、描画用のノードとエッジとして返します。`?hops=` は 1 または 2 で、範囲外の値は丸められます。近傍は名前順にたどり、`cap` 個のノードで打ち切り、打ち切った場合は `truncated` で知らせます。そのため同じグラフはどのインスタンスでも同じ図になります。ノードとエッジは言及ルールに従ってのみ表示され、呼び出し元が読める言及のない事実は描かれません。呼び出し元が見られないエンティティと存在しないエンティティは、どちらも同じ 404 になります。 |
| GET | `/api/kg/entities/:id` | bearer | `files:read` | resource | — | 1つのエンティティとその関係・言及。各言及は元文書の公開範囲でフィルタされます。 |
| POST | `/api/kg/extract` | bearer | `workflows:run` | role | `workflows` | チームの未抽出文書をインデックス化するワークフローをキューに追加します。 |
| POST | `/api/admin/seed` | bearer | `settings:manage` | role | — | 呼び出し元のチームにサンプルのノートと文書を投入する。 |
| GET | `/api/metrics` | bearer | `instance:read` | role | — | 運用メトリクス。 |
| GET | `/api/features` | bearer | — | — | — | チームの機能フラグ |
| POST | `/api/features/:name` | bearer | `settings:manage` | role | — | チームの機能を有効または無効にする。チームは上位の層が許可する範囲で厳しくできるが、緩めることはできない。 |
| GET | `/api/instance-features` | bearer | `instance:manage` | role | — | インスタンスがどの機能を許可しているか。キーが無い場合は許可。 |
| PUT | `/api/instance-features` | bearer | `instance:manage` | role | — | インスタンス全体で機能を無効にする。組織もチームも再び有効にはできない。 |
| GET | `/api/org/features` | bearer | `org:read` | role | — | 呼び出し元の会社がどの機能を許可しているか。 |
| PUT | `/api/org/features` | bearer | `org:manage` | role | — | 呼び出し元の会社で機能を無効にする。その配下のチームは再び有効にはできない。 |
| GET | `/api/plugins` | bearer | — | — | — | 読み込まれたプラグインと、そのツールおよびワークフロー。 |
| GET | `/api/mcp` | bearer | — | — | — | 設定済みのMCPサーバーと、その状態、有効なツール。`instance:read` があれば、各サーバーが提供するすべてのツール、モデルのコンテキストに占める量、接続に失敗した理由も返す。 |
| POST | `/api/mcp` | bearer | `instance:manage` | role | — | URLで接続するMCPサーバーを追加し、すぐに接続する。トークンは暗号化して保存され、返されることはない。ローカルプログラムはここでは追加できず、設定ファイルでのみ追加できる。ツールは最初は無効。 |
| POST | `/api/mcp/test` | bearer | `instance:manage` | role | — | MCPサーバーのアドレスとトークンを、保存せずに試す。`ok` は接続できたかどうかを示し、提供されるツールまたは失敗の理由も返す。 |
| PATCH | `/api/mcp/:server` | bearer | `instance:manage` | role | — | ここで追加したMCPサーバーを変更し、再接続する。トークンを省略すると維持され、nullで削除される。別のホストに変更する場合は、トークンを再入力する必要がある。 |
| DELETE | `/api/mcp/:server` | bearer | `instance:manage` | role | — | ここで追加したMCPサーバーを削除する。そのツールはすぐに使えなくなる。 |
| POST | `/api/mcp/:server/reconnect` | bearer | `instance:manage` | role | — | MCPサーバーに再接続し、ツール一覧を読み直す。設定ファイルのサーバーにも使える。起動時に利用できなかったサーバーでも、再起動は不要。 |
| PUT | `/api/mcp/:server/tools` | bearer | `instance:manage` | role | — | MCPサーバーのツールのうち、インスタンス全体で有効にするものを選ぶ。ツール名のリスト、または "all" を指定する。すぐに適用され、設定ファイルより優先される。 |
| DELETE | `/api/mcp/:server/tools` | bearer | `instance:manage` | role | — | ここで行った選択を取り消す。以後は設定ファイルのサーバー項目に従い、指定がなければツールは無効になる。 |
| GET | `/api/oop` | bearer | — | — | — | 接続済みのサンドボックス化（プロセス外）プラグインと、それらが要求できる機能。 |
| POST | `/api/tools/:name` | bearer | `settings:manage` | role | — | チーム用のツールを有効にする/無効にする |

## Plugin routes

Routes contributed by loaded plugins, mounted under `/api/x/<plugin>/`. **Auth** is the route's own declaration. `bearer` — the default, and every route before G13 — needs a session or API token. Its permission, when named, is checked by the platform before the handler runs unless the route declares the `resource` scope, in which case the plugin's handler decides who may use the one object the route names and must refuse on its own — `Checked` says which of the two it is. `public` needs no credential at all: the handler gets no principal, so it has no team context and no `can?`, and it must read no team data unless the route carries something that identifies the team itself. A public route is still subject to the platform's request limits, and it is declared in the plugin's route table — never inferred from a path. Matched after the core routes above.

| Method | Path | Plugin | Auth | Permission | Checked | Description |
|---|---|---|---|---|---|---|
| POST | `/api/x/diana/turn` | `diana` | bearer | `chat:use` | role | 1 ターン：録音またはテキストと、デバイスの履歴およびツールを受け取り、テキストとツール呼び出しを返す。 |
| POST | `/api/x/diana/speak` | `diana` | bearer | `chat:use` | role | 設定された音声合成モデルでテキストを読み上げ、base64 の 16 ビット PCM とそのサンプリングレートを返す。 |
| POST | `/api/x/diana/transcribe` | `diana` | bearer | `chat:use` | role | チャットモデルを呼ばずに録音を文字起こしする。 |
| GET | `/api/x/diana/corpora` | `diana` | bearer | `chat:use` | role | 呼び出した人が質問できる最上位フォルダーと、それぞれの検索可能な文書の数です。音声ページのフォルダー一覧に使います。 |
| POST | `/api/x/diana/ask` | `diana` | bearer | `chat:use` | role | 話した、または入力した質問に、チームの文書の一つのコーパス（キーの接頭辞）から答える。出典を示し、答えを音声でも返す。 |
| POST | `/api/x/diana/warm` | `diana` | bearer | `chat:use` | role | モデルを読み込み、デバイスのシステムプロンプトとツール（systemInstruction または system）を事前に読ませて、次のターンを温まった状態で始める。 |
| POST | `/api/x/diana/gemini/generate` | `diana` | bearer | `chat:use` | role | Gemini の generateContent 形式で 1 ターンを処理する（その形式をすでに話すデバイス向け）。音声メッセージの書き起こしは、返答の先頭に >> 行として置かれる。 |
| POST | `/api/x/diana/gemini/speak` | `diana` | bearer | `chat:use` | role | Gemini の TTS 応答の形式で音声を返す：16 ビット PCM の inlineData パート 1 つ。 |
| POST | `/api/x/diana/gemini/transcribe` | `diana` | bearer | `chat:use` | role | 録音の言葉を Gemini の応答形式で返す。小文字で句読点なし。チャットモデルは呼ばない。 |
| GET | `/api/x/example-tools/word-count` | `example-tools` | bearer | `chat:use` | role | ?text= の単語数を数える。 |
| POST | `/api/x/example-tools/word-count` | `example-tools` | bearer | `chat:use` | role | {text} の単語数を数える。 |
| GET | `/api/x/example-tools/ping` | `example-tools` | public | — | — | 公開のヘルスチェックです。トークンもプリンシパルも不要で、プレーンテキスト `pong` を返します。ルート表で public と宣言されており、チームのデータは読みません。 |
| GET | `/api/x/feeds/queue` | `feeds` | bearer | `files:read` | role | チームのフィード作業キュー。優先度の高い順、次に期限の近い順。?status= は open\|claimed\|done\|dropped\|all（既定：対応中の 2 つ）、?feed= はフィードのスラッグ、?skill= は 1 つのスキル、?limit= と ?offset= でページングします。各行は参照先のドキュメントに対してあらためて権限確認されるので、件数は「そこにある数」ではなく「呼び出し側が読める数」です。 |
| POST | `/api/x/feeds/items/:id/status` | `feeds` | bearer | `files:read` | role | キューの 1 件を別の状態へ移します：{"status": "claimed"}。オブジェクト ID はインスタンス全体で一意なので、ドキュメントに加えて行そのもののチームでも保護しています。 |
| POST | `/api/x/inbox/items` | `inbox` | bearer | `inbox:write` | role | 項目を登録するか、登録し直します。`{source, key, title, severity?: critical\|high\|normal\|low, kind?, scope?, body?, url?, data?, revision?}`。生きた行は `(source, key)` ごとにひとつです。同じ revision は証拠だけを更新し、異なる revision は内容を置き換えて、確認済みまたはスヌーズ中の項目を open に戻します。解決済みのキーは新しい行として開きます。応答はどれだったかを返し、outcome は created、reopened、refreshed、revised、resurfaced のいずれかです。 |
| POST | `/api/x/inbox/items/batch` | `inbox` | bearer | `inbox:write` | role | 最大100件の項目をひとつのトランザクションで登録または再登録します。すべて成功するか、すべて失敗するかのどちらかです。`{items: [{source, key, title, severity?, kind?, scope?, body?, url?, data?, revision?}]}` を渡します。応答は `{key, outcome}` を順に返します。指摘を一ページ分まとめて登録する呼び出し側が、部分的に成功することはありません。 |
| GET | `/api/x/inbox/items` | `inbox` | bearer | `inbox:read` | role | チームの受信箱を、重要度の高い順、次に待ち時間の長い順で返します。`?state=` は open\|acknowledged\|snoozed\|suppressed\|resolved のいずれか、カンマ区切りの複数、または all（既定は open と acknowledged）です。ほかに `?severity=`、`?source=`、`?kind=`、`?scope=`（完全一致のスコープ・ラベル）、`?scope_prefix=`（その接頭辞で始まるすべてのラベル）、`?limit=`/`?offset=` を使えます。期限が過ぎたスヌーズは open として返ります。 |
| GET | `/api/x/inbox/items/:id` | `inbox` | bearer | `inbox:read` | role | ひとつの項目とそのイベントを、起きた順の番号付きで返します。誰がいつ確認したか、そのときのメモ、すべての改訂と自動復帰を含みます。 |
| POST | `/api/x/inbox/items/:id/ack` | `inbox` | bearer | `inbox:write` | role | 未対応の項目を確認済みにします。`{note?}` を渡します。誰かが内容を見て対応中であることを示し、項目は受信箱に残りますが、対応待ちとしては数えません。生産側から新しい revision が届くと open に戻ります。 |
| POST | `/api/x/inbox/items/:id/snooze` | `inbox` | bearer | `inbox:write` | role | 指定した時刻まで項目を隠します。`{until: エポック秒, 最大90日先まで, note?}` を渡します。時刻を過ぎると open に戻ります。 |
| POST | `/api/x/inbox/items/:id/suppress` | `inbox` | bearer | `inbox:write` | role | 終了時刻を定めずに項目を静かに保ちます。`{note?}` を渡します。生産側が登録し続けても、証拠が動いても、項目が呼び戻されることはありません。戻すには再オープンします。 |
| POST | `/api/x/inbox/items/:id/reopen` | `inbox` | bearer | `inbox:write` | role | 確認済み、スヌーズ中、抑止中の項目を open に戻します。 |
| POST | `/api/x/inbox/items/:id/resolve` | `inbox` | bearer | `inbox:write` | role | 項目を確定して閉じます。`{note?}` を渡します。解決済みは終端の状態です。同じ `(source, key)` が後から登録されると、次の occurrence を持つ新しい行になります。 |
| GET | `/api/x/inbox/digest` | `inbox` | bearer | `inbox:read` | role | チーム全体またはひとつのスコープについて、まず何を見るかを返します。状態ごとの件数、重要度ごとの未対応件数、最も古い未対応項目の待ち時間、上位のいくつかです。`?scope=` は完全一致のラベル、`?scope_prefix=` はその配下を示します。解決済みの項目は数えません。 |
| GET | `/api/x/integrator-demo/eta` | `integrator-demo` | bearer | `chat:use` | role | ?lane= で指定したレーンの推定日数。 |
| POST | `/api/x/integrator-demo/eta` | `integrator-demo` | bearer | `chat:use` | role | {lane} の推定日数。 |
| GET | `/api/x/matrix/rooms` | `matrix` | bearer | `webhooks:manage` | role | このチームの Matrix ルーム購読、絞り込みに使えるイベント名、そしてこのインスタンスにホームサーバーが設定されているかどうかを返します。 |
| POST | `/api/x/matrix/rooms` | `matrix` | bearer | `webhooks:manage` | role | ルームへ通知します: {room_id, events?, label?, user_id?}。room_id は Matrix のルーム ID（`!abc:example.org`）で、エイリアスは受け付けません。ボットがあらかじめそのルームに参加している必要があります。 |
| PATCH | `/api/x/matrix/rooms/:id` | `matrix` | bearer | `webhooks:manage` | role | 購読の `events`、`label`、`active` を変更します。 |
| DELETE | `/api/x/matrix/rooms/:id` | `matrix` | bearer | `webhooks:manage` | role | ルームへの通知をやめます。 |
| POST | `/api/x/matrix/rooms/:id/test` | `matrix` | bearer | `webhooks:manage` | role | テスト通知を送ります。実際の通知とまったく同じジョブを通ります。 |
| PUT | `/api/x/public-diana/corpora/:slug` | `public-diana` | bearer | `settings:manage` | role | チームの文書の一つのコーパス（キーの接頭辞）を Diana の公開音声ページに公開する: {prefix, title?, active?}。質問は公開者として実行され、非公開の文書は引用せず、チームの予算を消費する。 |
| GET | `/api/x/public-diana/corpora` | `public-diana` | bearer | `settings:manage` | role | チームが公開しているコーパスの一覧。それぞれが参照する文書の数と、除外される非公開文書の数を含む。 |
| DELETE | `/api/x/public-diana/corpora/:slug` | `public-diana` | bearer | `settings:manage` | role | コーパスの公開を取り消す。公開ページはただちに応答しなくなる。 |
| GET | `/api/x/public-diana/c/:slug` | `public-diana` | public | — | — | 公開: 公開中のコーパスのタイトル。公開されたことがない、一時停止中、公開者が退出した、のいずれでも同じ拒否を返す。 |
| POST | `/api/x/public-diana/ask` | `public-diana` | public | — | — | 公開: 公開中の一つのコーパスへの、話した、または入力した質問。{corpus: slug, text \| audio, messages?, speak_first?}。アドレスごと・コーパスごとに回数を制限する。speak_first のときは最初の一文だけを音声にし、残りは /speak のために保持する。 |
| POST | `/api/x/public-diana/speak` | `public-diana` | public | — | — | 公開: speak_first で同じアドレスに返したばかりの回答の、後続の一片。{token, n}。各片は十分以内に一度だけ音声にし、呼び出し側が送った文から音声を作ることはない。 |

