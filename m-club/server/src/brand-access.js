import { one, requireThat } from './http.js';

export async function brandAccess(c,user,id,capability) {
  const brand = await one(c,`SELECT o.* FROM organizations o WHERE o.id=$1 AND
    ($2='admin'
      OR ($2='owner' AND EXISTS (SELECT 1 FROM memberships m JOIN branches b ON b.id=m.branch_id
        WHERE m.account_id=$3 AND b.organization_id=o.id))
      OR ($2 IN ('owner','cashier') AND $4<>'owner' AND EXISTS (
        SELECT 1 FROM brand_staff d WHERE d.account_id=$3 AND d.organization_id=o.id
        AND CASE WHEN $4='advertising' THEN d.advertising ELSE d.editorial END)))`,
    [id,user.role,user.id,capability]);
  requireThat(brand,404,'brand_not_found');
  return brand;
}

export const publishedPost = `p.state='published' AND p.publish_at<=now() AND o.active AND o.verified
  AND (p.branch_id IS NULL OR EXISTS (SELECT 1 FROM branches pb WHERE pb.id=p.branch_id AND pb.active))`;

export async function brandBranch(c,brand,branch) {
  if (branch == null) return null;
  const result = await one(c,'SELECT * FROM branches WHERE id=$1 AND organization_id=$2 AND active',[branch,brand]);
  requireThat(result,400,'invalid_brand_branch');
  return result;
}

export function isoDate(value) {
  const date = typeof value === 'string' && /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d{1,3})?Z$/.test(value)
    ? new Date(value) : null;
  requireThat(date && Number.isFinite(date.valueOf()),400,'invalid_date');
  return date;
}
