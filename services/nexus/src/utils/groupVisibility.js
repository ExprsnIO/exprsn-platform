const { Op } = require('sequelize');
const { GroupMembership } = require('../models');

/**
 * Sequelize condition limiting a Group query to rows the viewer may see:
 * every non-private group, plus the private groups they actively belong to.
 * Returns null for a platform admin, who is not limited.
 *
 * Combine it through Op.and so that caller-supplied visibility filters can
 * narrow the result but never widen it.
 *
 * @param {Object} [viewer]
 * @param {string} [viewer.userId] - signed-in user, absent for anonymous
 * @param {boolean} [viewer.isPlatformAdmin]
 * @returns {Promise<Object|null>}
 */
async function visibleGroupsCondition({ userId, isPlatformAdmin = false } = {}) {
  if (isPlatformAdmin) return null;

  const notPrivate = { visibility: { [Op.in]: ['public', 'unlisted'] } };
  if (!userId) return notPrivate;

  const memberships = await GroupMembership.findAll({
    where: { userId, status: 'active' },
    attributes: ['groupId']
  });
  if (memberships.length === 0) return notPrivate;

  return { [Op.or]: [notPrivate, { id: { [Op.in]: memberships.map((m) => m.groupId) } }] };
}

module.exports = { visibleGroupsCondition };
