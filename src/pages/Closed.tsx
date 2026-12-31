import { Helmet } from "react-helmet-async";
import { Link } from "react-router-dom";
import logoWhite from "@/assets/logo-mark-white.png";
import { LINE_OA_URL } from "@/config/line";
import { CLOSED_DESCRIPTION, CLOSED_TITLE, DEFAULT_OG_IMAGE, SITE_NAME, absoluteUrl } from "@/config/site";
import "./Closed.css";

/**
 * 結束公告頁。SITE_CLOSED（src/config/site.ts）為 true 時，所有公開網址都顯示這一頁。
 * 不用 <Seo>：後台「SEO 設定」對首頁的覆寫會蓋掉這裡的標題。
 */
const Closed = () => (
  <div className="closed-page">
    <Helmet>
      <title>{CLOSED_TITLE}</title>
      <meta name="description" content={CLOSED_DESCRIPTION} />
      <meta name="theme-color" content="#1b212b" />
      <link rel="canonical" href={absoluteUrl("/")} />
      <meta property="og:type" content="website" />
      <meta property="og:site_name" content={SITE_NAME} />
      <meta property="og:locale" content="zh_TW" />
      <meta property="og:title" content={CLOSED_TITLE} />
      <meta property="og:description" content={CLOSED_DESCRIPTION} />
      <meta property="og:url" content={absoluteUrl("/")} />
      <meta property="og:image" content={absoluteUrl(DEFAULT_OG_IMAGE)} />
    </Helmet>

    <header className="closed-brand">
      <img src={logoWhite} alt="" width={44} height={36} />
      <span>
        <strong>診斷室驗屋</strong>
        <small>Home Inspection &amp; Diagnostics</small>
      </span>
    </header>

    <main className="closed-main">
      <div className="closed-copy">
        <h1>
          診斷室驗屋
          <br />
          服務已結束
        </h1>
        <p>
          謝謝每一位把房子交給我們檢查的你。
          <br />
          官網已停止接受新的預約。
        </p>
        <p>
          已經預約，或驗屋後還有問題的客人，
          <br />
          請從官方 LINE 與我們聯絡。
        </p>
        <a href={LINE_OA_URL} target="_blank" rel="noopener noreferrer">
          聯絡官方 LINE
        </a>
      </div>

      <svg className="closed-house" viewBox="0 0 360 290" aria-hidden="true">
        <radialGradient id="closed-glow">
          <stop offset="0" stopColor="hsl(38 88% 72%)" stopOpacity=".5" />
          <stop offset="1" stopColor="hsl(38 88% 72%)" stopOpacity="0" />
        </radialGradient>
        <g fill="none" stroke="currentColor" strokeLinecap="round" strokeLinejoin="round">
          <path className="closed-ground" d="M6 276H354" strokeWidth="1.5" strokeDasharray="5 7" />
          <path d="M238 51V32h22v35" strokeWidth="2.5" opacity=".6" />
          <path d="M32 116 180 12l148 104" strokeWidth="4" />
          <rect x="58" y="116" width="244" height="160" rx="3" strokeWidth="4" />
        </g>
        <rect className="closed-light closed-light-1" x="87" y="158" width="38" height="38" />
        <rect className="closed-light closed-light-2" x="235" y="158" width="38" height="38" />
        <g fill="none" stroke="currentColor" strokeWidth="2.5" opacity=".75">
          <rect x="87" y="158" width="38" height="38" />
          <rect x="235" y="158" width="38" height="38" />
          <rect x="159" y="188" width="42" height="88" />
        </g>
        <circle cx="180" cy="174" r="46" fill="url(#closed-glow)" />
        <circle className="closed-bulb" cx="180" cy="174" r="3.5" />
      </svg>
    </main>

    <footer className="closed-foot">
      <span>&copy; 2026 診斷室驗屋</span>
      <Link to="/privacy">隱私權政策</Link>
    </footer>
  </div>
);

export default Closed;
