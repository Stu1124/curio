// The single hook for drawing a cover on the web player page.
// Uses the shared generator (toybox/shared/cover/cover.js, owned by the iOS/cover
// side) so web covers match the app. If it ever throws, fall back to flat bands.

// @ts-expect-error — plain script with a CommonJS export; see cover.d.ts note below.
import CurioCoverModule from "../../../../shared/cover/cover.js";
import type { Meta } from "../meta";

interface CoverApi {
  generateCover(input: { palette: string[]; pattern: string; seed: number | string; title?: string }): {
    titleColor: string;
    bg: string;
  };
  coverToSVG(cover: unknown, opts?: { idPrefix?: string; grain?: boolean }): string;
}

const CurioCover = CurioCoverModule as CoverApi;

export interface RenderedCover {
  svg: string;
  titleColor: string;
  bg: string;
}

export function renderCover(meta: Meta): RenderedCover {
  try {
    const cover = CurioCover.generateCover({ ...meta.cover, title: meta.title });
    return { svg: CurioCover.coverToSVG(cover, { idPrefix: "cv" }), titleColor: cover.titleColor, bg: cover.bg };
  } catch (e) {
    console.log(`[cover] shared generator failed, using flat fallback: ${(e as Error).message}`);
    const [bg, primary, accent] = meta.cover.palette;
    const svg =
      `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 300 400">` +
      `<rect width="300" height="400" fill="${bg}"/>` +
      `<rect y="40" width="300" height="70" fill="${primary}"/>` +
      `<rect y="130" width="300" height="34" fill="${accent}"/>` +
      `</svg>`;
    return { svg, titleColor: "#17150F", bg };
  }
}
