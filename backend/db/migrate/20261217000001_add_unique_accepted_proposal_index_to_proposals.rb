# 1つの案件で承諾できる提案を1件に限る。承諾サービスのロックを通らない書き込みもDBで止める
class AddUniqueAcceptedProposalIndexToProposals < ActiveRecord::Migration[7.0]
  def change
    add_index :proposals, :job_id,
              unique: true,
              where: "status = 'accepted'",
              name: "index_proposals_on_job_id_accepted_unique"
  end
end
