require 'rails_helper'

# 同じ制作リクエストへの承諾が同時に走ったときに、契約が二重にできないことを確かめる。
# スレッドごとに別のDB接続を使うため、このファイルだけトランザクションでの巻き戻しを使わない。
RSpec.describe ProductionRequestAcceptanceService, 'concurrent acceptance' do
  self.use_transactional_tests = false

  let!(:client) { User.create!(email: 'race-pr-client@example.com', password: 'password123', is_client: true) }
  let!(:musician) { User.create!(email: 'race-pr-musician@example.com', password: 'password123', is_musician: true) }
  let!(:production_request) do
    ProductionRequest.create!(
      client: client, musician: musician, title: 'BGM', description: 'desc', budget_jpy: 80_000, delivery_days: 14
    )
  end

  # 最初の書き込みの直前で2スレッドを待ち合わせる（修正後は1秒で待ち合わせをやめて進む）
  before do
    barrier = Concurrent::CyclicBarrier.new(2)
    allow_any_instance_of(ProductionRequest).to receive(:update!).and_wrap_original do |original, *args|
      barrier.wait(1)
      original.call(*args)
    end
  end

  after do
    [ConversationParticipant, Conversation, Contract, ProductionRequest, User].each(&:delete_all)
  end

  def accept_concurrently
    Array.new(2) do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          request = ProductionRequest.find(production_request.id)
          [described_class.call(production_request: request, actor: User.find(musician.id)), nil]
        end
      rescue StandardError => e
        [nil, e]
      end
    end.map(&:value)
  end

  it '同じ制作リクエストを同時に承諾しても、契約は1件で、もう一方は422で理由を返す' do
    outcomes = accept_concurrently
    results = outcomes.map(&:first).compact
    exceptions = outcomes.map(&:last).compact

    expect(exceptions).to be_empty
    expect(Contract.count).to eq(1)
    expect(results.count(&:success?)).to eq(1)

    failed = results.reject(&:success?)
    expect(failed.size).to eq(1)
    expect(failed.first.status).to eq(:unprocessable_entity)
    expect(['リクエストは既に承諾されています', '契約が既に存在します']).to include(failed.first.error)
  end
end
